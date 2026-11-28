const adminStatus = document.querySelector("#admin-status");
const adminForm = document.querySelector("#admin-form");
const schoolSelect = document.querySelector("#admin-school");
const studentNumberInput = document.querySelector("#student-number");
const classYearSelect = document.querySelector("#class-year");
const issueButton = document.querySelector("#issue-code");
const formMessage = document.querySelector("#form-message");
const codeResult = document.querySelector("#code-result");
const issuedCode = document.querySelector("#issued-code");
const copyButton = document.querySelector("#copy-code");
const copyMessage = document.querySelector("#copy-message");
const signOutButton = document.querySelector("#sign-out");
const bulkSection = document.querySelector("#bulk-section");
const studentCsv = document.querySelector("#student-csv");
const bulkMessage = document.querySelector("#bulk-message");
const bulkPreview = document.querySelector("#bulk-preview");
const bulkSummary = document.querySelector("#bulk-summary");
const bulkTableBody = document.querySelector("#bulk-table-body");
const issueBulkCodes = document.querySelector("#issue-bulk-codes");
const bulkResult = document.querySelector("#bulk-result");
const bulkResultSummary = document.querySelector("#bulk-result-summary");
const bulkCodesBody = document.querySelector("#bulk-codes-body");
const downloadCodes = document.querySelector("#download-codes");
const adminRequestsSection = document.querySelector("#admin-requests-section");
const adminRequestsList = document.querySelector("#admin-requests-list");
const indexPoolSection = document.querySelector("#index-pool-section");
const indexCsv = document.querySelector("#index-csv");
const indexPoolMessage = document.querySelector("#index-pool-message");
const indexPreview = document.querySelector("#index-preview");
const indexPreviewSummary = document.querySelector("#index-preview-summary");
const indexPreviewBody = document.querySelector("#index-preview-body");
const uploadIndexPool = document.querySelector("#upload-index-pool");
const indexPoolBody = document.querySelector("#index-pool-body");
let indexRows = [];
let bulkStudents = [];
let bulkIssuedCodes = [];

function showIssueMessage(message) {
  formMessage.textContent = message;
}

async function getFunctionErrorMessage(error, fallback) {
  if (error.context && typeof error.context.json === "function") {
    try {
      const response = await error.context.json();
      if (response && typeof response.error === "string") return response.error;
    } catch (parseError) {
      console.error("Could not read the school administration response:", parseError);
    }
  }
  return fallback;
}

async function loadIndexNumbers() {
  const client = window.shsSupabase;
  if (!client) return;
  const { data, error } = await client.functions.invoke("school-admin", {
    body: { action: "list-index-numbers" }
  });
  if (error) {
    indexPoolMessage.textContent = await getFunctionErrorMessage(error, "The index-number pool could not be loaded.");
    return;
  }
  const numbers = data && Array.isArray(data.index_numbers) ? data.index_numbers : [];
  indexPoolBody.replaceChildren();
  if (numbers.length === 0) {
    const tr = document.createElement("tr");
    const td = document.createElement("td");
    td.colSpan = 5;
    td.textContent = "No index numbers uploaded.";
    tr.append(td);
    indexPoolBody.append(tr);
    return;
  }
  numbers.forEach((number) => {
    const tr = document.createElement("tr");
    const values = [number.index_number, number.academic_year, number.class_year.toUpperCase(), number.status];
    values.forEach((value) => {
      const td = document.createElement("td");
      td.textContent = value;
      tr.append(td);
    });
    const actionTd = document.createElement("td");
    if (number.status === "pending") {
      const approve = document.createElement("button");
      approve.type = "button";
      approve.textContent = "Approve";
      approve.addEventListener("click", () => updateIndexNumber(number.id, "approve-index-number"));
      actionTd.append(approve);
    } else if (number.status === "assigned") {
      const release = document.createElement("button");
      release.type = "button";
      release.textContent = "Release";
      release.addEventListener("click", () => updateIndexNumber(number.id, "release-index-number"));
      actionTd.append(release);
    } else if (number.status === "approved") {
      const reject = document.createElement("button");
      reject.type = "button";
      reject.textContent = "Reject";
      reject.addEventListener("click", () => updateIndexNumber(number.id, "reject-index-number"));
      actionTd.append(reject);
    }
    tr.append(actionTd);
    indexPoolBody.append(tr);
  });
}

async function updateIndexNumber(numberId, action) {
  const client = window.shsSupabase;
  if (!client) return;
  const { error } = await client.functions.invoke("school-admin", {
    body: { action, number_id: numberId }
  });
  if (error) {
    indexPoolMessage.textContent = await getFunctionErrorMessage(error, "The index-number status could not be updated.");
    return;
  }
  await loadIndexNumbers();
}

async function loadAdminRequests() {
  const client = window.shsSupabase;
  if (!client) return;
  const { data, error } = await client.functions.invoke("school-admin", {
    body: { action: "list-admin-requests" }
  });
  if (error) {
    adminRequestsList.textContent = await getFunctionErrorMessage(error, "Administrator requests could not be loaded.");
    return;
  }

  const requests = data && Array.isArray(data.requests) ? data.requests : [];
  adminRequestsList.replaceChildren();
  const pending = requests.filter((request) => request.status === "pending");
  if (pending.length === 0) {
    adminRequestsList.textContent = "No pending administrator requests.";
    return;
  }

  pending.forEach((request) => {
    const card = document.createElement("article");
    card.className = "admin-request-card";
    const name = document.createElement("strong");
    name.textContent = request.full_name;
    const email = document.createElement("div");
    email.textContent = `Email: ${request.email}`;
    const phone = document.createElement("div");
    phone.textContent = request.phone ? `Phone: ${request.phone}` : "Phone: not provided";
    const message = document.createElement("div");
    message.textContent = request.message ? `Reason: ${request.message}` : "Reason: not provided";
    const actions = document.createElement("div");
    actions.className = "admin-request-actions";

    const approve = document.createElement("button");
    approve.type = "button";
    approve.textContent = "Approve";
    approve.addEventListener("click", () => reviewAdminRequest(request.id, "approve-admin-request", card));

    const reject = document.createElement("button");
    reject.type = "button";
    reject.textContent = "Reject";
    reject.addEventListener("click", () => reviewAdminRequest(request.id, "reject-admin-request", card));

    actions.append(approve, reject);
    card.append(name, email, phone, message, actions);
    adminRequestsList.append(card);
  });
}

async function reviewAdminRequest(requestId, action, card) {
  const client = window.shsSupabase;
  if (!client) return;
  const { data, error } = await client.functions.invoke("school-admin", {
    body: { action, request_id: requestId }
  });
  if (error) {
    card.append(document.createTextNode(await getFunctionErrorMessage(error, "The request could not be reviewed.")));
    return;
  }
  if (action === "approve-admin-request" && data && typeof data.registration_code === "string") {
    const codeText = document.createElement("div");
    codeText.textContent = `Approved. Share this school-admin invitation code privately: ${data.registration_code}`;
    card.append(codeText);
  } else {
    card.textContent = "Request rejected.";
  }
  await loadAdminRequests();
}

async function loadAdminSchools() {
  const client = window.shsSupabase;
  if (!client) {
    adminStatus.textContent = window.shsSupabaseInitError?.message || "The account service is unavailable. Reload the page and try again.";
    return;
  }

  const { data: sessionData, error: sessionError } = await client.auth.getSession();
  if (sessionError) {
    console.error("Could not check the school administrator sign-in:", sessionError);
    adminStatus.textContent = "We couldn't check your sign-in. Please sign in again.";
    return;
  }

  if (!sessionData.session) {
    adminStatus.textContent = "Sign in with the teacher account approved for school administration.";
    return;
  }

  signOutButton.disabled = false;
  const { data, error } = await client.functions.invoke("school-admin", {
    body: { action: "list-schools" }
  });

  if (error) {
    console.error("Could not load school administrator access:", error);
    adminStatus.textContent = await getFunctionErrorMessage(error, "School administrator access could not be checked.");
    return;
  }

  if (!data || !Array.isArray(data.schools)) {
    adminStatus.textContent = "The school administrator service returned an invalid response.";
    return;
  }

  if (data.schools.length === 0) {
    adminStatus.textContent = "This teacher account has not been approved as a school administrator. Contact the platform administrator.";
    return;
  }

  data.schools.forEach((school) => {
    if (typeof school.slug !== "string" || typeof school.name !== "string") return;
    const option = document.createElement("option");
    option.value = school.slug;
    option.textContent = school.name;
    schoolSelect.append(option);
  });

  if (schoolSelect.options.length === 2) {
    schoolSelect.selectedIndex = 1;
  }

  adminStatus.textContent = "Administrator access verified.";
  adminForm.hidden = true;
  bulkSection.hidden = false;
  adminRequestsSection.hidden = false;
  indexPoolSection.hidden = false;
  if (window.location.hash === "#index-pool-section") {
    indexPoolSection.scrollIntoView({ behavior: "smooth", block: "start" });
  }
  await loadAdminRequests();
  await loadIndexNumbers();
  issueButton.disabled = false;
}

function parseCsv(text) {
  const rows = [];
  let row = [];
  let field = "";
  let quoted = false;

  for (let i = 0; i < text.length; i++) {
    const char = text[i];
    if (char === '"') {
      if (quoted && text[i + 1] === '"') {
        field += '"';
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (char === "," && !quoted) {
      row.push(field.trim());
      field = "";
    } else if ((char === "\n" || char === "\r") && !quoted) {
      if (char === "\r" && text[i + 1] === "\n") i++;
      row.push(field.trim());
      if (row.some((value) => value !== "")) rows.push(row);
      row = [];
      field = "";
    } else {
      field += char;
    }
  }

  row.push(field.trim());
  if (row.some((value) => value !== "")) rows.push(row);
  return rows;
}

function normalizeClassYear(value) {
  const normalized = value.trim().toLowerCase().replace(/[\s_-]/g, "");
  if (normalized === "shs1" || normalized === "1" || normalized === "form1") return "shs1";
  if (normalized === "shs2" || normalized === "2" || normalized === "form2") return "shs2";
  if (normalized === "shs3" || normalized === "3" || normalized === "form3") return "shs3";
  return "";
}

indexCsv.addEventListener("change", async () => {
  indexPoolMessage.textContent = "";
  indexPreview.hidden = true;
  indexRows = [];
  const file = indexCsv.files && indexCsv.files[0];
  if (!file) return;
  if (file.size > 1048576) {
    indexPoolMessage.textContent = "The CSV file is too large. Keep it below 1 MB.";
    return;
  }
  try {
    const rows = parseCsv(await file.text());
    if (rows.length < 2) throw new Error("The CSV must contain a header row and at least one index number.");
    const headers = rows[0].map((header) => header.toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^_|_$/g, ""));
    const numberIndex = headers.findIndex((header) => ["index_number", "official_index_number", "number"].includes(header));
    const yearIndex = headers.findIndex((header) => ["academic_year", "year"].includes(header));
    const classIndex = headers.findIndex((header) => ["class_year", "shs_year", "form"].includes(header));
    if (numberIndex < 0 || yearIndex < 0 || classIndex < 0) {
      throw new Error("CSV headers must include index_number, academic_year, and class_year.");
    }
    const seen = new Set();
    const problems = [];
    for (let i = 1; i < rows.length; i++) {
      const row = rows[i];
      if (!row.some((value) => value !== "")) continue;
      const indexNumber = (row[numberIndex] || "").trim().toUpperCase();
      const academicYear = (row[yearIndex] || "").trim();
      let classYear = (row[classIndex] || "").trim().toLowerCase();
      if (/^shs[\s_-]?1$|^1$|^form1$/i.test(classYear)) classYear = "shs1";
      else if (/^shs[\s_-]?2$|^2$|^form2$/i.test(classYear)) classYear = "shs2";
      else if (/^shs[\s_-]?3$|^3$|^form3$/i.test(classYear)) classYear = "shs3";
      const rowProblems = [];
      if (!/^[A-Z0-9][A-Z0-9._/-]{0,63}$/.test(indexNumber)) rowProblems.push("invalid index number");
      if (!/^\d{4}\/\d{4}$/.test(academicYear)) rowProblems.push("invalid academic year");
      if (!["shs1", "shs2", "shs3"].includes(classYear)) rowProblems.push("invalid SHS year");
      if (seen.has(indexNumber.toLowerCase())) rowProblems.push("duplicate index number");
      seen.add(indexNumber.toLowerCase());
      if (rowProblems.length) problems.push(`Row ${i + 1}: ${rowProblems.join(", ")}`);
      indexRows.push({ index_number: indexNumber, academic_year: academicYear, class_year: classYear });
    }
    if (indexRows.length > 10000) throw new Error("Upload no more than 10,000 index numbers at a time.");
    if (problems.length) {
      indexPoolMessage.textContent = problems.slice(0, 8).join("; ");
      indexRows = [];
      return;
    }
    indexPreviewBody.replaceChildren();
    indexRows.forEach((row) => {
      const tr = document.createElement("tr");
      [row.index_number, row.academic_year, row.class_year.toUpperCase()].forEach((value) => {
        const td = document.createElement("td");
        td.textContent = value;
        tr.append(td);
      });
      indexPreviewBody.append(tr);
    });
    indexPreviewSummary.textContent = `${indexRows.length} index number(s) ready for upload and approval.`;
    indexPreview.hidden = false;
  } catch (error) {
    indexPoolMessage.textContent = error.message || "The index-number CSV could not be read.";
  }
});

uploadIndexPool.addEventListener("click", async () => {
  if (indexRows.length === 0) return;
  uploadIndexPool.disabled = true;
  indexPoolMessage.textContent = "";
  const client = window.shsSupabase;
  try {
    const { error } = await client.functions.invoke("school-admin", {
      body: {
        action: "upload-index-numbers",
        school_slug: schoolSelect.value,
        index_numbers: indexRows
      }
    });
    if (error) throw new Error(await getFunctionErrorMessage(error, "The index-number pool could not be uploaded."));
    indexRows = [];
    indexPreview.hidden = true;
    indexCsv.value = "";
    indexPoolMessage.textContent = "Index numbers uploaded as pending approval.";
    await loadIndexNumbers();
  } catch (error) {
    indexPoolMessage.textContent = error.message || "The index-number pool could not be uploaded.";
  } finally {
    uploadIndexPool.disabled = false;
  }
});

studentCsv.addEventListener("change", async () => {
  bulkMessage.textContent = "";
  bulkPreview.hidden = true;
  bulkResult.hidden = true;
  bulkStudents = [];
  bulkCodesBody.replaceChildren();

  const file = studentCsv.files && studentCsv.files[0];
  if (!file) return;
  if (file.size > 1048576) {
    bulkMessage.textContent = "The CSV file is too large. Keep it below 1 MB.";
    return;
  }

  try {
    const text = await file.text();
    const rows = parseCsv(text);
    if (rows.length < 2) {
      throw new Error("The CSV must contain a header row and at least one student.");
    }

    const headers = rows[0].map((header) => header.toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^_|_$/g, ""));
    const numberIndex = headers.findIndex((header) => ["student_number", "student_id", "school_student_number", "index"].includes(header));
    const nameIndex = headers.findIndex((header) => ["full_name", "student_name", "name"].includes(header));
    const yearIndex = headers.findIndex((header) => ["class_year", "year", "class", "level", "form"].includes(header));
    const codeIndex = headers.findIndex((header) => ["registration_code", "form_code", "code"].includes(header));
    if (numberIndex < 0 || nameIndex < 0 || yearIndex < 0 || codeIndex < 0) {
      throw new Error("CSV headers must include student_number, full_name, class_year, and registration_code.");
    }

    const seen = new Set();
    const seenCodes = new Set();
    const invalid = [];
    bulkStudents = [];
    for (let index = 1; index < rows.length; index++) {
      const row = rows[index];
      if (!row.some((value) => value !== "")) continue;
      const studentNumber = (row[numberIndex] || "").trim();
      const fullName = (row[nameIndex] || "").trim();
      const classYear = normalizeClassYear(row[yearIndex] || "");
      const registrationCode = (row[codeIndex] || "").trim().toUpperCase();
      const numberKey = studentNumber.toLowerCase();
      const rowProblems = [];

      if (!/^[a-z0-9][a-z0-9./_-]{0,63}$/i.test(studentNumber)) rowProblems.push("invalid student number");
      if (fullName.length < 2 || fullName.length > 120) rowProblems.push("invalid full name");
      if (!classYear) rowProblems.push("invalid year");
      if (!/^[A-Z0-9_-]{6,48}$/.test(registrationCode)) rowProblems.push("invalid printed registration code");
      if (seen.has(numberKey)) rowProblems.push("duplicate student number");
      if (seenCodes.has(registrationCode)) rowProblems.push("duplicate printed registration code");
      if (rowProblems.length) invalid.push(`Row ${index + 1}: ${rowProblems.join(", ")}`);
      seen.add(numberKey);
      seenCodes.add(registrationCode);
      bulkStudents.push({ student_number: studentNumber, full_name: fullName, class_year: classYear, registration_code: registrationCode });
    }

    if (bulkStudents.length === 0) throw new Error("The CSV contains no student rows.");
    if (bulkStudents.length > 500) throw new Error("Upload no more than 500 students at a time.");
    if (invalid.length) {
      bulkMessage.textContent = invalid.slice(0, 8).join("; ");
      return;
    }

    bulkTableBody.replaceChildren();
    bulkStudents.forEach((student) => {
      const tr = document.createElement("tr");
      [student.student_number, student.full_name, student.class_year.toUpperCase(), student.registration_code].forEach((value) => {
        const td = document.createElement("td");
        td.textContent = value;
        tr.append(td);
      });
      bulkTableBody.append(tr);
    });
    bulkSummary.textContent = `${bulkStudents.length} row(s) ready. Confirm to verify these student details and purchased-form codes.`;
    bulkPreview.hidden = false;
  } catch (error) {
    bulkMessage.textContent = error.message || "The CSV could not be read.";
  }
});

issueBulkCodes.addEventListener("click", async () => {
  const client = window.shsSupabase;
  if (!client || bulkStudents.length === 0) return;

  issueBulkCodes.disabled = true;
  issueBulkCodes.firstChild.textContent = "Issuing codes… ";
  bulkMessage.textContent = "";

  try {
    const { data, error } = await client.functions.invoke("school-admin", {
      body: {
        action: "issue-student-codes-bulk",
        school_slug: schoolSelect.value,
        students: bulkStudents
      }
    });
    if (error) throw new Error(await getFunctionErrorMessage(error, "The bulk registration codes could not be issued."));
    if (!data || !Array.isArray(data.students)) throw new Error("The bulk service returned an invalid response.");

    bulkIssuedCodes = data.students;
    bulkCodesBody.replaceChildren();
    bulkIssuedCodes.forEach((student) => {
      const tr = document.createElement("tr");
      [student.student_number, student.full_name, student.class_year.toUpperCase(), student.registration_code].forEach((value) => {
        const td = document.createElement("td");
        td.textContent = value;
        tr.append(td);
      });
      bulkCodesBody.append(tr);
    });
    bulkResultSummary.textContent = `${data.issued_count} student records and purchased-form codes verified.`;
    bulkResult.hidden = false;
  } catch (error) {
    bulkMessage.textContent = error.message || "The bulk registration codes could not be issued.";
  } finally {
    issueBulkCodes.disabled = false;
    issueBulkCodes.firstChild.textContent = "Verify student list and purchased codes ";
  }
});

downloadCodes.addEventListener("click", () => {
  if (bulkIssuedCodes.length === 0) return;
  const escapeCsv = (value) => `"${String(value).replace(/"/g, '""')}"`;
  const csv = [
    ["student_number", "full_name", "class_year", "registration_code"].map(escapeCsv).join(","),
    ...bulkIssuedCodes.map((student) => [
      student.student_number,
      student.full_name,
      student.class_year,
      student.registration_code
    ].map(escapeCsv).join(","))
  ].join("\r\n");
  const url = URL.createObjectURL(new Blob([csv], { type: "text/csv;charset=utf-8" }));
  const link = document.createElement("a");
  link.href = url;
  link.download = "accra-academy-registration-codes.csv";
  document.body.append(link);
  link.click();
  link.remove();
  URL.revokeObjectURL(url);
});

adminForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  showIssueMessage("");
  copyMessage.textContent = "";
  codeResult.hidden = true;
  issuedCode.textContent = "";

  const client = window.shsSupabase;
  if (!client) {
    showIssueMessage(window.shsSupabaseInitError?.message || "The account service is unavailable. Reload the page and try again.");
    return;
  }

  issueButton.disabled = true;
  issueButton.firstChild.textContent = "Issuing code… ";

  try {
    const { data, error } = await client.functions.invoke("school-admin", {
      body: {
        action: "issue-student-code",
        school_slug: schoolSelect.value,
        student_number: studentNumberInput.value.trim(),
        class_year: classYearSelect.value
      }
    });

    if (error) {
      console.error("Student registration code issuance failed:", error);
      throw new Error(await getFunctionErrorMessage(error, "The registration code could not be issued."));
    }

    if (!data || typeof data.registration_code !== "string") {
      throw new Error("The school administration service did not return a registration code.");
    }

    issuedCode.textContent = data.registration_code;
    studentNumberInput.value = "";
    codeResult.hidden = false;
  } catch (error) {
    console.error("Student registration code issuance could not be completed:", error);
    showIssueMessage(error.message || "The registration code could not be issued. Please try again.");
  } finally {
    issueButton.disabled = false;
    issueButton.firstChild.textContent = "Issue one-time code ";
  }
});

copyButton.addEventListener("click", async () => {
  try {
    await navigator.clipboard.writeText(issuedCode.textContent);
    copyMessage.textContent = "Copied. Share the code privately.";
  } catch (error) {
    console.error("Could not copy the student registration code:", error);
    copyMessage.textContent = "Copy is unavailable. Select the code above and copy it manually.";
  }
});

signOutButton.addEventListener("click", async () => {
  signOutButton.disabled = true;
  const { error } = await window.shsSupabase.auth.signOut();
  if (error) {
    console.error("Could not sign out:", error);
    adminStatus.textContent = "Sign-out failed. Please try again.";
    signOutButton.disabled = false;
    return;
  }
  window.location.replace("index.html");
});

loadAdminSchools().catch((error) => {
  console.error("Could not load the school administration page:", error);
  adminStatus.textContent = "School administrator access could not be loaded. Please reload and try again.";
});
