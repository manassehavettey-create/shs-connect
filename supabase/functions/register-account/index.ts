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

function normalizeIdentity(value: string): string {
  return value.trim().toLowerCase();
}

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

async function studentAuthEmail(schoolSlug: string, studentId: string): Promise<string> {
  const hash = await sha256Hex(`${schoolSlug}:${normalizeIdentity(studentId)}`);
  return `student-${hash}@students.shsconnect.invalid`;
}

function validEmail(value: string): boolean {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
}

async function handleRegistration(request: Request): Promise<Response> {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (request.method !== "POST") {
    return respond(405, { error: "Use POST to register an account." });
  }

  const projectUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!projectUrl || !serviceRoleKey) {
    console.error("Supabase server credentials are not available to the registration function.");
    return respond(500, { error: "Account registration is not configured. Contact the site administrator." });
  }

  const contentLength = Number(request.headers.get("content-length") || "0");
  if (contentLength > 4096) {
    return respond(413, { error: "The registration request is too large." });
  }

  let payload: Record<string, unknown>;
  try {
    const body = await request.text();
    if (new TextEncoder().encode(body).length > 4096) {
      return respond(413, { error: "The registration request is too large." });
    }
    const parsed: unknown = JSON.parse(body);
    if (!isRecord(parsed)) {
      return respond(400, { error: "The registration request was not valid." });
    }
    payload = parsed;
  } catch (error) {
    console.error("Invalid registration JSON:", error);
    return respond(400, { error: "The registration request was not valid." });
  }

  const schoolSlug = isString(payload.school_slug) ? payload.school_slug.trim() : "";
  const role = isString(payload.role) ? payload.role : "";
  const fullName = isString(payload.full_name) ? payload.full_name.trim() : "";
  const identity = isString(payload.identity) ? payload.identity.trim() : "";
  const classYear = role === "student" && isString(payload.class_year) ? payload.class_year : null;
  const studentEmail = isString(payload.student_email) ? normalizeIdentity(payload.student_email) : "";
  const parentPhone = isString(payload.parent_phone) ? payload.parent_phone.trim() : "";
  const registrationCode = isString(payload.registration_code) ? payload.registration_code.trim().toUpperCase() : "";
  const password = isString(payload.password) ? payload.password : "";

  if (!/^[a-z0-9-]{2,64}$/.test(schoolSlug) || !["student", "teacher", "school_admin"].includes(role)) {
    return respond(400, { error: "Choose a valid school and account type." });
  }

  if (fullName.length < 2 || fullName.length > 120 || /[\u0000-\u001f]/.test(fullName)) {
    return respond(400, { error: "Enter a valid name." });
  }

  if (identity.length < 2 || identity.length > 120 || /[\u0000-\u001f]/.test(identity)) {
    return respond(400, { error: "Enter a valid student ID or school email." });
  }

  if (role === "student" && (!/^[a-z0-9][a-z0-9./_-]{0,63}$/i.test(identity) || !["shs1", "shs2", "shs3"].includes(classYear || ""))) {
    return respond(400, { error: "Enter a valid existing school student number and class year." });
  }

  if (role === "student" && (studentEmail.length > 120 || !validEmail(studentEmail))) {
    return respond(400, { error: "Enter a valid student email address." });
  }

  const parentPhoneDigits = parentPhone.replace(/\D/g, "");
  if (role === "student" && (parentPhone.length > 32 || /[\u0000-\u001f]/.test(parentPhone) || parentPhoneDigits.length < 7 || parentPhoneDigits.length > 15)) {
    return respond(400, { error: "Enter a valid parent or guardian phone number." });
  }

  if ((role === "teacher" || role === "school_admin") && !validEmail(identity)) {
    return respond(400, { error: "Enter a valid staff email address." });
  }

  if (password.length < 12 || password.length > 128) {
    return respond(400, { error: "Use a password between 12 and 128 characters." });
  }

  if (!/^[A-Z0-9_-]{6,48}$/.test(registrationCode)) {
    return respond(400, { error: "Enter the registration code printed on your purchased form." });
  }

  const admin = createClient(projectUrl, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false }
  });
  const codeHash = await sha256Hex(registrationCode);
  const normalizedIdentity = normalizeIdentity(identity);

  const { data: codeRoster, error: codeRosterError } = await admin
    .from("student_rosters")
    .select("student_number, class_year, status")
    .eq("school_slug", schoolSlug)
    .eq("registration_code_hash", codeHash)
    .maybeSingle();

  if (codeRosterError) {
    console.error("Could not check the printed registration code:", codeRosterError.code);
    return respond(500, { error: "Your purchased-form code could not be checked. Contact the school administrator." });
  }

  if (!codeRoster) {
    return respond(400, { error: "This printed registration code is not in your school's verified student list." });
  }

  if (codeRoster.status !== "verified") {
    return respond(400, { error: "This printed registration code has not been verified by your school yet." });
  }

  if (normalizeIdentity(String(codeRoster.student_number)) !== normalizedIdentity
      || codeRoster.class_year !== classYear) {
    return respond(400, { error: "This code exists, but it does not match the entered student number or class year." });
  }

  const { data: existingCode, error: existingCodeError } = await admin
    .from("registration_codes")
    .select("used_at, expires_at")
    .eq("code_hash", codeHash)
    .maybeSingle();

  if (existingCodeError) {
    console.error("Could not check the printed code usage:", existingCodeError.code);
    return respond(500, { error: "Your purchased-form code could not be checked. Contact the school administrator." });
  }

  if (existingCode && existingCode.used_at) {
    return respond(400, { error: "This printed registration code has already been used." });
  }

  if (existingCode && new Date(existingCode.expires_at).getTime() <= Date.now()) {
    return respond(400, { error: "This printed registration code has expired." });
  }

  const { data: issuedCodes, error: consumeError } = await admin.rpc("consume_registration_code", {
    p_code_hash: codeHash,
    p_school_slug: schoolSlug,
    p_role: role,
    p_identity: normalizedIdentity,
    p_class_year: classYear
  });

  if (consumeError) {
    console.error("Could not validate a registration code:", consumeError);
    return respond(500, { error: "Registration could not be checked. Contact the site administrator." });
  }

  if (!Array.isArray(issuedCodes) || issuedCodes.length !== 1) {
    return respond(400, { error: "That code is invalid, expired, already used, or doesn't match your school details." });
  }

  let loginIdentity = normalizedIdentity;
  let reservedSchoolIndexNumber: string | null = null;
  if (role === "student") {
    try {
      const { data: schoolIndexNumber, error: schoolIndexNumberError } = await admin.rpc(
        "issue_school_index_number",
        {
          p_school_slug: schoolSlug,
          p_class_year: classYear,
          p_academic_year: "2026/2027"
        }
      );
      if (schoolIndexNumberError) {
        console.error("Could not issue a school index number:", schoolIndexNumberError);
        const { error: releaseError } = await admin.rpc("release_registration_code", { p_code_hash: codeHash });
        if (releaseError) console.error("Could not release a registration code after index-number generation failed:", releaseError);
        return respond(500, { error: "Your index number couldn't be assigned. Contact the school administrator before trying again." });
      }

      if (!isString(schoolIndexNumber)) {
        const { error: releaseError } = await admin.rpc("release_registration_code", { p_code_hash: codeHash });
        if (releaseError) console.error("Could not release a registration code when no school index number was available:", releaseError);
        return respond(409, { error: "No approved index numbers are available for this school and academic year. Contact your school administrator." });
      }

      loginIdentity = schoolIndexNumber;
      reservedSchoolIndexNumber = schoolIndexNumber;
    } catch (error) {
      console.error("Could not request a student index number:", error);
      const { error: releaseError } = await admin.rpc("release_registration_code", { p_code_hash: codeHash });
      if (releaseError) console.error("Could not release a registration code after index-number generation failed:", releaseError);
      return respond(500, { error: "Your index number couldn't be assigned. Contact the school administrator before trying again." });
    }
  }

  const authEmail = role === "student"
    ? await studentAuthEmail(schoolSlug, loginIdentity)
    : normalizedIdentity;

  let createdUserId: string | null = null;
  try {
    const { data: created, error: createError } = await admin.auth.admin.createUser({
      email: authEmail,
      password,
      email_confirm: true,
      app_metadata: { school_slug: schoolSlug, role },
      user_metadata: { display_name: fullName }
    });

    if (createError || !created.user) {
      if (createError) console.error("Could not create an auth account:", createError.status, createError.code);
      if (reservedSchoolIndexNumber) {
        await admin.rpc("release_school_index_number", {
          p_school_slug: schoolSlug,
          p_index_number: reservedSchoolIndexNumber
        });
      }
      const { error: releaseError } = await admin.rpc("release_registration_code", { p_code_hash: codeHash });
      if (releaseError) console.error("Could not release a registration code after account creation failed:", releaseError);
      return respond(400, { error: "An account couldn't be created for those details. Check the ID or email, or contact your school administrator." });
    }

    createdUserId = created.user.id;
    const { error: profileError } = await admin.from("profiles").insert({
      user_id: createdUserId,
      school_slug: schoolSlug,
      role,
      display_name: fullName,
      student_id: role === "student" ? identity.trim() : null,
      index_number: role === "student" ? loginIdentity : null,
      class_year: role === "student" ? issuedCodes[0].issued_class_year : null,
      academic_year: role === "student" ? "2026/2027" : null,
      email: role === "student" ? studentEmail : normalizedIdentity,
      parent_phone: role === "student" ? parentPhone : null
    });

    if (profileError) {
      console.error("Could not create the account profile:", profileError.code);
      const { error: deleteError } = await admin.auth.admin.deleteUser(createdUserId);
      if (deleteError) console.error("Could not remove an account with no profile:", deleteError.status, deleteError.code);
      createdUserId = null;
      if (reservedSchoolIndexNumber) {
        await admin.rpc("release_school_index_number", {
          p_school_slug: schoolSlug,
          p_index_number: reservedSchoolIndexNumber
        });
      }
      const { error: releaseError } = await admin.rpc("release_registration_code", { p_code_hash: codeHash });
      if (releaseError) console.error("Could not release a registration code after profile creation failed:", releaseError);
      return respond(500, { error: "Your account couldn't be finished. Contact the school administrator before trying again." });
    }

    if (role === "student") {
      const { error: indexAssignmentError } = await admin
        .from("school_index_numbers")
        .update({
          assigned_to: createdUserId,
          status: "assigned",
          assigned_at: new Date().toISOString(),
          updated_at: new Date().toISOString()
        })
        .eq("school_slug", schoolSlug)
        .eq("index_number", loginIdentity)
        .eq("status", "assigned")
        .select("id")
        .single();
      if (indexAssignmentError) {
        console.error("Could not persist the school index-number assignment:", indexAssignmentError.code);
        const { error: deleteError } = await admin.auth.admin.deleteUser(createdUserId);
        if (deleteError) console.error("Could not remove an account after its index assignment failed:", deleteError.status, deleteError.code);
        createdUserId = null;
        const { error: releaseIndexError } = await admin.rpc("release_school_index_number", {
          p_school_slug: schoolSlug,
          p_index_number: loginIdentity
        });
        if (releaseIndexError) console.error("Could not release a school index number after assignment failed:", releaseIndexError);
        const { error: releaseCodeError } = await admin.rpc("release_registration_code", { p_code_hash: codeHash });
        if (releaseCodeError) console.error("Could not release a registration code after index assignment failed:", releaseCodeError);
        return respond(500, { error: "Your account couldn't be finished. Contact the school administrator before trying again." });
      }
    }

    if (role === "school_admin") {
      const { error: adminGrantError } = await admin.from("school_admins").insert({
        user_id: createdUserId,
        school_slug: schoolSlug
      });
      if (adminGrantError) {
        console.error("Could not grant school administrator access:", adminGrantError.code);
        const { error: deleteError } = await admin.auth.admin.deleteUser(createdUserId);
        if (deleteError) console.error("Could not remove an account after admin access failed:", deleteError.status, deleteError.code);
        createdUserId = null;
        const { error: releaseError } = await admin.rpc("release_registration_code", { p_code_hash: codeHash });
        if (releaseError) console.error("Could not release a registration code after admin grant failed:", releaseError);
        return respond(500, { error: "The school administrator account could not be authorized. Contact the platform administrator." });
      }
    }
  } catch (error) {
    console.error("Unexpected account provisioning failure:", error instanceof Error ? error.name : "Unknown error");
    if (createdUserId) {
      const { error: deleteError } = await admin.auth.admin.deleteUser(createdUserId);
      if (deleteError) console.error("Could not clean up a partially created account:", deleteError.status, deleteError.code);
    }
    if (reservedSchoolIndexNumber) {
      await admin.rpc("release_school_index_number", {
        p_school_slug: schoolSlug,
        p_index_number: reservedSchoolIndexNumber
      });
    }
    const { error: releaseError } = await admin.rpc("release_registration_code", { p_code_hash: codeHash });
    if (releaseError) console.error("Could not release a registration code after an unexpected failure:", releaseError);
    return respond(500, { error: "Your account couldn't be finished. Contact the school administrator before trying again." });
  }

  return respond(201, { ok: true, index_number: role === "student" ? loginIdentity : null });
}

Deno.serve(async (request: Request) => {
  try {
    return await handleRegistration(request);
  } catch (error) {
    console.error("Registration request failed:", error instanceof Error ? error.name : "Unknown error");
    return respond(500, { error: "Registration could not be completed. Contact the school administrator." });
  }
});
