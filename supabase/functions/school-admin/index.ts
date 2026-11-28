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

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

async function handleRequest(request: Request): Promise<Response> {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (request.method !== "POST") {
    return respond(405, { error: "Use POST to access school administration." });
  }

  const projectUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!projectUrl || !anonKey || !serviceRoleKey) {
    console.error("School administration is not configured.");
    return respond(500, { error: "School administration is not configured. Contact the platform administrator." });
  }

  const contentLength = Number(request.headers.get("content-length") || "0");
  if (contentLength > 1048576) {
    return respond(413, { error: "The request is too large." });
  }

  const authorization = request.headers.get("authorization") || "";
  const bearerMatch = authorization.match(/^Bearer\s+(\S+)$/i);
  if (!bearerMatch) {
    return respond(401, { error: "Sign in with an approved school administrator account." });
  }

  const authClient = createClient(projectUrl, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false }
  });
  const { data: userData, error: userError } = await authClient.auth.getUser(bearerMatch[1]);
  if (userError || !userData.user) {
    return respond(401, { error: "Your session is invalid or expired. Sign in again." });
  }

  let payload: Record<string, unknown>;
  try {
    const body = await request.text();
    if (new TextEncoder().encode(body).length > 1048576) {
      return respond(413, { error: "The request is too large." });
    }

    const parsed: unknown = JSON.parse(body);
    if (!isRecord(parsed)) {
      return respond(400, { error: "The request was not valid." });
    }
    payload = parsed;
  } catch (error) {
    console.error("Invalid school administration request:", error instanceof Error ? error.name : "Unknown error");
    return respond(400, { error: "The request was not valid." });
  }

  const action = isString(payload.action) ? payload.action : "";
  if (!["list-schools", "issue-student-code", "issue-student-codes-bulk", "list-admin-requests", "approve-admin-request", "reject-admin-request", "upload-index-numbers", "list-index-numbers", "approve-index-number", "reject-index-number", "release-index-number"].includes(action)) {
    return respond(400, { error: "Choose a valid school administration action." });
  }

  const admin = createClient(projectUrl, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false }
  });
  const { data: profile, error: profileError } = await admin
    .from("profiles")
    .select("role")
    .eq("user_id", userData.user.id)
    .maybeSingle();

  if (profileError) {
    console.error("Could not verify the school administrator profile:", profileError.code);
    return respond(500, { error: "School administrator access could not be checked." });
  }

  if (!profile || profile.role !== "school_admin") {
    return respond(403, { error: "School administrator access is not enabled for this account." });
  }

  const { data: memberships, error: membershipError } = await admin
    .from("school_admins")
    .select("school_slug")
    .eq("user_id", userData.user.id);

  if (membershipError) {
    console.error("Could not load school administrator access:", membershipError.code);
    return respond(500, { error: "School administrator access could not be checked." });
  }

  const schoolSlugs = [...new Set((memberships || []).map((membership) => membership.school_slug))];
  if (action === "upload-index-numbers") {
    const schoolSlug = isString(payload.school_slug) ? payload.school_slug.trim() : "";
    const numbersValue = payload.index_numbers;
    if (!/^[a-z0-9-]{2,64}$/.test(schoolSlug) || !schoolSlugs.includes(schoolSlug)) {
      return respond(403, { error: "You are not authorized to manage index numbers for that school." });
    }
    if (!Array.isArray(numbersValue) || numbersValue.length === 0) {
      return respond(400, { error: "Upload at least one index number." });
    }
    if (numbersValue.length > 10000) {
      return respond(413, { error: "Upload no more than 10,000 index numbers at a time." });
    }

    const seen = new Set<string>();
    const rows: Array<{ school_slug: string; index_number: string; academic_year: string; class_year: string; status: string }> = [];
    for (const value of numbersValue) {
      if (!isRecord(value)) return respond(400, { error: "The index-number list contains an invalid row." });
      const indexNumber = isString(value.index_number) ? value.index_number.trim().toUpperCase() : "";
      const academicYear = isString(value.academic_year) ? value.academic_year.trim() : "2026/2027";
      const classYear = isString(value.class_year) ? value.class_year.trim().toLowerCase() : "";
      if (!/^[A-Z0-9][A-Z0-9._/-]{0,63}$/.test(indexNumber)) {
        return respond(400, { error: "An index number in the uploaded list is invalid." });
      }
      if (!/^\d{4}\/\d{4}$/.test(academicYear)) {
        return respond(400, { error: "Academic year must use YYYY/YYYY." });
      }
      if (!["shs1", "shs2", "shs3"].includes(classYear)) {
        return respond(400, { error: "Every index-number row must use shs1, shs2, or shs3." });
      }
      const key = indexNumber.toLowerCase();
      if (seen.has(key)) return respond(400, { error: "The index-number list contains duplicate numbers." });
      seen.add(key);
      rows.push({ school_slug: schoolSlug, index_number: indexNumber, academic_year: academicYear, class_year: classYear, status: "pending" });
    }

    for (const row of rows) {
      const { data: existing, error: lookupError } = await admin
        .from("school_index_numbers")
        .select("id")
        .eq("school_slug", schoolSlug)
        .ilike("index_number", row.index_number)
        .maybeSingle();
      if (lookupError) return respond(500, { error: "The index-number pool could not be checked." });
      if (existing) continue;
      const { error: insertError } = await admin
        .from("school_index_numbers")
        .insert(row);
      if (insertError) return respond(500, { error: "The index-number pool could not be uploaded." });
    }
    return respond(201, { uploaded_count: rows.length });
  }

  if (action === "list-index-numbers") {
    if (schoolSlugs.length === 0) return respond(200, { index_numbers: [] });
    const { data: numbers, error } = await admin
      .from("school_index_numbers")
      .select("id, school_slug, index_number, academic_year, class_year, status, assigned_at")
      .in("school_slug", schoolSlugs)
      .order("created_at", { ascending: false })
      .limit(10000);
    if (error) return respond(500, { error: "The index-number pool could not be loaded." });
    return respond(200, { index_numbers: numbers || [] });
  }

  if (["approve-index-number", "reject-index-number", "release-index-number"].includes(action)) {
    const numberId = isString(payload.number_id) ? payload.number_id.trim() : "";
    if (!/^[0-9a-f-]{36}$/i.test(numberId)) return respond(400, { error: "Choose a valid index-number row." });
    const { data: row, error: lookupError } = await admin
      .from("school_index_numbers")
      .select("id, school_slug, status")
      .eq("id", numberId)
      .maybeSingle();
    if (lookupError) return respond(500, { error: "The index-number row could not be checked." });
    if (!row || !schoolSlugs.includes(row.school_slug)) return respond(403, { error: "You cannot manage this index number." });

    const nextStatus = action === "approve-index-number" ? "approved" : action === "reject-index-number" ? "rejected" : "released";
    const updateValues: Record<string, unknown> = { status: nextStatus, updated_at: new Date().toISOString() };
    if (action === "approve-index-number") {
      updateValues.approved_by = userData.user.id;
      updateValues.approved_at = new Date().toISOString();
    }
    if (action === "release-index-number") {
      updateValues.assigned_to = null;
      updateValues.assigned_at = null;
    }
    const { error: updateError } = await admin.from("school_index_numbers").update(updateValues).eq("id", numberId);
    if (updateError) return respond(500, { error: "The index-number status could not be updated." });
    return respond(200, { updated: true, status: nextStatus });
  }

  if (action === "list-admin-requests") {
    if (schoolSlugs.length === 0) return respond(200, { requests: [] });
    const { data: requests, error: requestsError } = await admin
      .from("school_admin_requests")
      .select("id, school_slug, full_name, email, phone, message, status, created_at")
      .in("school_slug", schoolSlugs)
      .order("created_at", { ascending: false })
      .limit(200);
    if (requestsError) {
      console.error("Could not load school administrator requests:", requestsError.code);
      return respond(500, { error: "Administrator requests could not be loaded." });
    }
    return respond(200, { requests: requests || [] });
  }

  if (action === "approve-admin-request" || action === "reject-admin-request") {
    const requestId = isString(payload.request_id) ? payload.request_id.trim() : "";
    if (!/^[0-9a-f-]{36}$/i.test(requestId)) {
      return respond(400, { error: "Choose a valid administrator request." });
    }

    const { data: requestRow, error: requestError } = await admin
      .from("school_admin_requests")
      .select("id, school_slug, email")
      .eq("id", requestId)
      .eq("status", "pending")
      .maybeSingle();
    if (requestError) {
      console.error("Could not load the school administrator request:", requestError.code);
      return respond(500, { error: "The administrator request could not be checked." });
    }
    if (!requestRow || !schoolSlugs.includes(requestRow.school_slug)) {
      return respond(403, { error: "You are not authorized to review this administrator request." });
    }

    if (action === "reject-admin-request") {
      const { error: rejectError } = await admin
        .from("school_admin_requests")
        .update({ status: "rejected", reviewed_by: userData.user.id, reviewed_at: new Date().toISOString() })
        .eq("id", requestId);
      if (rejectError) {
        console.error("Could not reject the administrator request:", rejectError.code);
        return respond(500, { error: "The request could not be rejected." });
      }
      return respond(200, { rejected: true });
    }

    const { data: registrationCode, error: issueError } = await admin.rpc("issue_registration_code", {
      p_school_slug: requestRow.school_slug,
      p_role: "school_admin",
      p_identity: requestRow.email,
      p_class_year: null
    });
    if (issueError || !isString(registrationCode)) {
      if (issueError) console.error("Could not issue the approved administrator code:", issueError.code);
      return respond(500, { error: "The approved administrator code could not be issued." });
    }

    const { error: approveError } = await admin
      .from("school_admin_requests")
      .update({ status: "approved", reviewed_by: userData.user.id, reviewed_at: new Date().toISOString() })
      .eq("id", requestId);
    if (approveError) {
      console.error("Could not approve the administrator request:", approveError.code);
      return respond(500, { error: "The request could not be approved." });
    }
    return respond(201, { approved: true, registration_code: registrationCode, expires_in_days: 14 });
  }

  if (action === "list-schools") {
    if (schoolSlugs.length === 0) {
      return respond(200, { schools: [] });
    }

    const { data: schools, error: schoolError } = await admin
      .from("schools")
      .select("slug, name")
      .eq("is_active", true)
      .in("slug", schoolSlugs)
      .order("name");

    if (schoolError) {
      console.error("Could not load authorized schools:", schoolError.code);
      return respond(500, { error: "Your authorized schools could not be loaded." });
    }

    return respond(200, { schools: schools || [] });
  }

  const schoolSlug = isString(payload.school_slug) ? payload.school_slug.trim() : "";
  const studentNumber = isString(payload.student_number) ? payload.student_number.trim() : "";
  const classYear = isString(payload.class_year) ? payload.class_year : "";

  if (!/^[a-z0-9-]{2,64}$/.test(schoolSlug) || !schoolSlugs.includes(schoolSlug)) {
    return respond(403, { error: "You are not authorized to manage registrations for that school." });
  }

  if (!/^[a-z0-9][a-z0-9./_-]{0,63}$/i.test(studentNumber)) {
    return respond(400, { error: "Enter the student's existing school number." });
  }

  if (!["shs1", "shs2", "shs3"].includes(classYear)) {
    return respond(400, { error: "Choose the student's current SHS year." });
  }

  const { data: school, error: activeSchoolError } = await admin
    .from("schools")
    .select("slug")
    .eq("slug", schoolSlug)
    .eq("is_active", true)
    .maybeSingle();

  if (activeSchoolError) {
    console.error("Could not verify the selected school:", activeSchoolError.code);
    return respond(500, { error: "The selected school could not be verified." });
  }

  if (!school) {
    return respond(400, { error: "The selected school is not active." });
  }

  if (action === "issue-student-codes-bulk") {
    const studentsValue = payload.students;
    if (!Array.isArray(studentsValue) || studentsValue.length === 0) {
      return respond(400, { error: "Upload at least one student row." });
    }
    if (studentsValue.length > 500) {
      return respond(413, { error: "Upload no more than 500 students at a time." });
    }

    const seenNumbers = new Set<string>();
    const seenCodes = new Set<string>();
    const normalizedStudents: Array<{ school_slug: string; student_number: string; full_name: string; class_year: string; registration_code: string }> = [];
    for (const value of studentsValue) {
      if (!isRecord(value)) {
        return respond(400, { error: "The student list contains an invalid row." });
      }

      const studentNumber = isString(value.student_number) ? value.student_number.trim() : "";
      const fullName = isString(value.full_name) ? value.full_name.trim() : "";
      const classYear = isString(value.class_year) ? value.class_year.trim().toLowerCase() : "";
      const registrationCode = isString(value.registration_code) ? value.registration_code.trim().toUpperCase() : "";
      const normalizedNumber = studentNumber.toLowerCase();

      if (!/^[a-z0-9][a-z0-9./_-]{0,63}$/i.test(studentNumber)) {
        return respond(400, { error: "A student number in the uploaded list is invalid." });
      }
      if (fullName.length < 2 || fullName.length > 120 || /[\u0000-\u001f]/.test(fullName)) {
        return respond(400, { error: "A full name in the uploaded list is invalid." });
      }
      if (!["shs1", "shs2", "shs3"].includes(classYear)) {
        return respond(400, { error: "Every student row must use shs1, shs2, or shs3." });
      }
      if (!/^[A-Z0-9_-]{6,48}$/.test(registrationCode)) {
        return respond(400, { error: "Every student row must include a valid printed registration code." });
      }
      if (seenNumbers.has(normalizedNumber)) {
        return respond(400, { error: "The uploaded list contains duplicate student numbers." });
      }
      if (seenCodes.has(registrationCode)) {
        return respond(400, { error: "The uploaded list contains duplicate printed registration codes." });
      }
      seenNumbers.add(normalizedNumber);
      seenCodes.add(registrationCode);
      normalizedStudents.push({
        school_slug: schoolSlug,
        student_number: studentNumber,
        full_name: fullName,
        class_year: classYear,
        registration_code: registrationCode
      });
    }

    for (const student of normalizedStudents) {
      const { data: existingRoster, error: lookupError } = await admin
        .from("student_rosters")
        .select("id")
        .eq("school_slug", schoolSlug)
        .ilike("student_number", student.student_number)
        .maybeSingle();
      if (lookupError) {
        console.error("Could not check the verified student roster:", lookupError.code);
        return respond(500, { error: "The verified student list could not be saved." });
      }

      const rosterValues = {
        school_slug: schoolSlug,
        student_number: student.student_number,
        full_name: student.full_name,
        class_year: student.class_year,
        registration_code_hash: await sha256Hex(student.registration_code),
        status: "verified",
        created_by: userData.user.id,
        updated_at: new Date().toISOString()
      };
      const rosterResult = existingRoster
        ? await admin.from("student_rosters").update(rosterValues).eq("id", existingRoster.id)
        : await admin.from("student_rosters").insert(rosterValues);
      if (rosterResult.error) {
        console.error("Could not save the verified student roster:", rosterResult.error.code);
        return respond(500, { error: "The verified student list could not be saved." });
      }
    }

    const codes: Array<{ student_number: string; full_name: string; class_year: string; registration_code: string }> = [];
    for (const student of normalizedStudents) {
      const { data: registrationCode, error: issueError } = await admin.rpc("issue_fixed_registration_code", {
        p_school_slug: schoolSlug,
        p_role: "student",
        p_identity: student.student_number,
        p_class_year: student.class_year,
        p_code: student.registration_code
      });
      if (issueError || !isString(registrationCode)) {
        if (issueError) console.error("Could not bulk issue a student registration code:", issueError.code);
        return respond(500, { error: "One or more registration codes could not be issued. Review the uploaded list and try again." });
      }
      codes.push({
        student_number: student.student_number,
        full_name: student.full_name,
        class_year: student.class_year,
        registration_code: registrationCode
      });
    }

    return respond(201, { issued_count: codes.length, students: codes, expires_in_days: 14 });
  }

  const { data: registrationCode, error: issueError } = await admin.rpc("issue_registration_code", {
    p_school_slug: schoolSlug,
    p_role: "student",
    p_identity: studentNumber,
    p_class_year: classYear
  });

  if (issueError || !isString(registrationCode)) {
    if (issueError) console.error("Could not issue a student registration code:", issueError.code);
    return respond(500, { error: "The registration code could not be issued. Contact the platform administrator." });
  }

  return respond(201, { registration_code: registrationCode, expires_in_days: 14 });
}

Deno.serve(async (request: Request) => {
  try {
    return await handleRequest(request);
  } catch (error) {
    console.error("School administration request failed:", error instanceof Error ? error.name : "Unknown error");
    return respond(500, { error: "School administration could not be completed." });
  }
});
