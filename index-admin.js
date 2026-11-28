const adminStatus = document.querySelector("#index-admin-status");
const adminContent = document.querySelector("#index-admin-content");
const schoolSelect = document.querySelector("#index-admin-school");
const indexCsv = document.querySelector("#index-csv");
const indexPoolMessage = document.querySelector("#index-pool-message");
const indexPreview = document.querySelector("#index-preview");
const indexPreviewSummary = document.querySelector("#index-preview-summary");
const indexPreviewBody = document.querySelector("#index-preview-body");
const uploadIndexPool = document.querySelector("#upload-index-pool");
const indexPoolBody = document.querySelector("#index-pool-body");
const signOutButton = document.querySelector("#sign-out");
let indexRows = [];

async function getFunctionErrorMessage(error, fallback) {
  if (error.context && typeof error.context.json === "function") {
    try {
      const response = await error.context.json();
      if (response && typeof response.error === "string") return response.error;
    } catch (parseError) {
      console.error("Could not read the index-number service response:", parseError);
    }
  }
  return fallback;
}

async function loadIndexNumbers() {
  const client = window.shsSupabase;
  if (!client || !schoolSelect.value) return;

  indexPoolBody.replaceChildren();
  indexPoolMessage.textContent = "Loading index numbers…";
  const { data, error } = await client.functions.invoke("school-admin", {
    body: { action: "list-index-numbers", school_slug: schoolSelect.value }
  });
  if (error) {
    indexPoolMessage.textContent = await getFunctionErrorMessage(error, "The index-number pool could not be loaded.");
    return;
  }
  if (!data || !Array.isArray(data.index_numbers)) {
    indexPoolMessage.textContent = "The index-number service returned an invalid response.";
    return;
  }

  const numbers = data.index_numbers.filter((number) => number.school_slug === schoolSelect.value);
  indexPoolMessage.textContent = "";
  indexPoolBody.replaceChildren();
  if (numbers.length === 0) {
    const tr = document.createElement("tr");
    const td = document.createElement("td");
    td.colSpan = 5;
    td.textContent = "No index numbers uploaded for this school.";
    tr.append(td);
    indexPoolBody.append(tr);
    return;
  }

  numbers.forEach((number) => {
    const tr = document.createElement("tr");
    [number.index_number, number.academic_year, number.class_year.toUpperCase(), number.status].forEach((value) => {
      const td = document.createElement("td");
      td.textContent = value;
      tr.append(td);
    });

    const actionTd = document.createElement("td");
    const action = number.status === "pending"
      ? ["Approve", "approve-index-number"]
      : number.status === "assigned"
        ? ["Release", "release-index-number"]
        : number.status === "approved"
          ? ["Reject", "reject-index-number"]
          : null;
    if (action) {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = action[0];
      button.addEventListener("click", () => updateIndexNumber(number.id, action[1], button));
      actionTd.append(button);
    }
    tr.append(actionTd);
    indexPoolBody.append(tr);
  });
}

async function updateIndexNumber(numberId, action, button) {
  const client = window.shsSupabase;
  if (!client) return;

  button.disabled = true;
  indexPoolMessage.textContent = "";
  try {
    const { error } = await client.functions.invoke("school-admin", {
      body: { action, number_id: numberId }
    });
    if (error) throw new Error(await getFunctionErrorMessage(error, "The index-number status could not be updated."));
    await loadIndexNumbers();
  } catch (error) {
    indexPoolMessage.textContent = error.message || "The index-number status could not be updated.";
  } finally {
    button.disabled = false;
  }
}

schoolSelect.addEventListener("change", () => {
  loadIndexNumbers().catch((error) => {
    console.error("Could not load school index numbers:", error);
    indexPoolMessage.textContent = "The index-number pool could not be loaded.";
  });
});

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
    const rows = window.shsCsv.parse(await file.text());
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
      const classYear = window.shsCsv.normalizeClassYear(row[classIndex] || "");
      const rowProblems = [];
      if (!/^[A-Z0-9][A-Z0-9._/-]{0,63}$/.test(indexNumber)) rowProblems.push("invalid index number");
      if (!/^\d{4}\/\d{4}$/.test(academicYear)) rowProblems.push("invalid academic year");
      if (!classYear) rowProblems.push("invalid SHS year");
      if (seen.has(indexNumber.toLowerCase())) rowProblems.push("duplicate index number");
      seen.add(indexNumber.toLowerCase());
      if (rowProblems.length) problems.push(`Row ${i + 1}: ${rowProblems.join(", ")}`);
      indexRows.push({ index_number: indexNumber, academic_year: academicYear, class_year: classYear });
    }

    if (indexRows.length === 0) throw new Error("The CSV contains no index-number rows.");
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
    indexRows = [];
    indexPoolMessage.textContent = error.message || "The index-number CSV could not be read.";
  }
});

uploadIndexPool.addEventListener("click", async () => {
  if (indexRows.length === 0 || !schoolSelect.value) return;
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

async function loadIndexAdmin() {
  const client = window.shsSupabase;
  if (!client) {
    adminStatus.textContent = window.shsSupabaseInitError?.message || "The account service is unavailable. Check your internet connection and reload.";
    return;
  }

  const { data: sessionData, error: sessionError } = await client.auth.getSession();
  if (sessionError) {
    console.error("Could not check the index administrator sign-in:", sessionError);
    adminStatus.textContent = "We couldn't check your sign-in. Please sign in again.";
    return;
  }
  if (!sessionData.session) {
    adminStatus.textContent = "Sign in with an account approved for school administration.";
    return;
  }

  signOutButton.disabled = false;
  const { data, error } = await client.functions.invoke("school-admin", {
    body: { action: "list-schools" }
  });
  if (error) {
    console.error("Could not load index administrator access:", error);
    adminStatus.textContent = await getFunctionErrorMessage(error, "School administrator access could not be checked.");
    return;
  }
  if (!data || !Array.isArray(data.schools)) {
    adminStatus.textContent = "The school administrator service returned an invalid response.";
    return;
  }
  if (data.schools.length === 0) {
    adminStatus.textContent = "This account is not approved to manage any school's index numbers.";
    return;
  }

  data.schools.forEach((school) => {
    if (typeof school.slug !== "string" || typeof school.name !== "string") return;
    const option = document.createElement("option");
    option.value = school.slug;
    option.textContent = school.name;
    schoolSelect.append(option);
  });
  if (schoolSelect.options.length === 2) schoolSelect.selectedIndex = 1;
  if (!schoolSelect.value) {
    adminStatus.textContent = "No authorized school was available to manage.";
    return;
  }

  adminStatus.textContent = "Administrator access verified.";
  adminContent.hidden = false;
  await loadIndexNumbers();
}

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

loadIndexAdmin().catch((error) => {
  console.error("Could not load the index-number page:", error);
  adminStatus.textContent = "Index-number administration could not be loaded. Please reload and try again.";
});
