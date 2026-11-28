import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json"
};

function respond(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders });
}

function isString(value: unknown): value is string {
  return typeof value === "string";
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return respond(405, { error: "Use POST." });
  }

  const projectUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!projectUrl || !serviceRoleKey) {
    return respond(500, { error: "School information is unavailable." });
  }

  let payload: Record<string, unknown>;
  try {
    const body = await request.text();
    if (new TextEncoder().encode(body).length > 4096) {
      return respond(413, { error: "The request is too large." });
    }
    const parsed: unknown = JSON.parse(body);
    if (!isRecord(parsed)) return respond(400, { error: "Invalid request." });
    payload = parsed;
  } catch {
    return respond(400, { error: "Invalid request." });
  }

  const action = isString(payload.action) ? payload.action : "";
  const schoolSlug = isString(payload.school_slug) ? payload.school_slug.trim() : "";
  if (!/^[a-z0-9-]{2,64}$/.test(schoolSlug)) {
    return respond(400, { error: "Choose a valid school." });
  }

  const admin = createClient(projectUrl, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false }
  });
  const { data: school, error: schoolError } = await admin
    .from("schools")
    .select("slug, name")
    .eq("slug", schoolSlug)
    .eq("is_active", true)
    .maybeSingle();

  if (schoolError) {
    console.error("Could not load school information:", schoolError.code);
    return respond(500, { error: "School information could not be loaded." });
  }
  if (!school) return respond(404, { error: "School not found." });

  if (action === "school-admin-status") {
    const { count, error } = await admin
      .from("school_admins")
      .select("user_id", { count: "exact", head: true })
      .eq("school_slug", schoolSlug);
    if (error) {
      console.error("Could not check school administrator status:", error.code);
      return respond(500, { error: "School administrator status could not be checked." });
    }
    return respond(200, {
      school,
      has_approved_admin: (count || 0) > 0
    });
  }

  if (action === "submit-admin-request") {
    const fullName = isString(payload.full_name) ? payload.full_name.trim() : "";
    const email = isString(payload.email) ? payload.email.trim().toLowerCase() : "";
    const phone = isString(payload.phone) ? payload.phone.trim() : "";
    const message = isString(payload.message) ? payload.message.trim() : "";
    if (fullName.length < 2 || fullName.length > 120) {
      return respond(400, { error: "Enter your full name." });
    }
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 120) {
      return respond(400, { error: "Enter a valid email address." });
    }
    if (phone.length > 32 || (phone && phone.replace(/\D/g, "").length < 7)) {
      return respond(400, { error: "Enter a valid phone number." });
    }
    if (message.length > 500) {
      return respond(400, { error: "Keep the message under 500 characters." });
    }

    const { error: insertError } = await admin
      .from("school_admin_requests")
      .insert({
        school_slug: schoolSlug,
        full_name: fullName,
        email,
        phone: phone || null,
        message: message || null,
        status: "pending"
      });
    if (insertError) {
      console.error("Could not submit school administrator request:", insertError.code);
      return respond(500, { error: "Your request could not be submitted." });
    }
    return respond(201, { submitted: true });
  }

  return respond(400, { error: "Choose a valid action." });
});
