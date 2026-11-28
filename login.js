const roleButtons = document.querySelectorAll(".role-option");
const identityLabel = document.querySelector("#identity-label");
const identityInput = document.querySelector("#identity");
const passwordInput = document.querySelector("#password");
const passwordToggle = document.querySelector("#toggle-password");
const loginForm = document.querySelector("#login-form");
const formMessage = document.querySelector("#form-message");
const schoolStatus = document.querySelector("#school-status");
const schoolSelect = document.querySelector("#school");
const submitButton = document.querySelector("#login-submit");
let activeRole = "student";

function showMessage(message) {
  formMessage.textContent = message;
}

roleButtons.forEach((button) => {
  button.addEventListener("click", () => {
    activeRole = button.dataset.role;
    const isTeacher = activeRole === "teacher";
    const isSchoolAdmin = activeRole === "school_admin";
    const isStaff = isTeacher || isSchoolAdmin;
    roleButtons.forEach((roleButton) => {
      const selected = roleButton === button;
      roleButton.classList.toggle("selected", selected);
      roleButton.setAttribute("aria-pressed", String(selected));
    });

    identityLabel.textContent = isStaff ? "School email" : "Index number or student ID";
    identityInput.placeholder = isStaff ? "Enter your school email" : "Enter your index number";
    identityInput.type = isStaff ? "email" : "text";
    identityInput.autocomplete = "username";
    showMessage("");
  });
});

passwordToggle.addEventListener("click", () => {
  const revealPassword = passwordInput.type === "password";
  passwordInput.type = revealPassword ? "text" : "password";
  passwordToggle.textContent = revealPassword ? "Hide" : "Show";
  passwordToggle.setAttribute("aria-pressed", String(revealPassword));
});

loginForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  showMessage("");

  const client = window.shsSupabase;
  const schoolSlug = schoolSelect.value;
  const identity = identityInput.value.trim();
  const password = passwordInput.value;

  if (!client) {
    showMessage(window.shsSupabaseInitError?.message || "The sign-in service is unavailable. Check your internet connection and reload.");
    return;
  }

  submitButton.disabled = true;
  submitButton.firstChild.textContent = "Signing in… ";

  try {
    const email = activeRole === "student"
      ? await window.shsStudentAuthEmail(schoolSlug, identity)
      : identity.toLowerCase();
    const { data, error } = await client.auth.signInWithPassword({ email, password });

    if (error) {
      console.error("Sign-in failed:", error);
      throw new Error("We couldn't sign you in. Check your school, role, ID or email, and password.");
    }

    const { data: profile, error: profileError } = await client
      .from("profiles")
      .select("user_id, school_slug, role")
      .eq("user_id", data.user.id)
      .single();

    if (profileError || !profile || profile.school_slug !== schoolSlug || profile.role !== activeRole) {
      if (profileError) console.error("Could not verify the signed-in profile:", profileError);
      const { error: signOutError } = await client.auth.signOut();
      if (signOutError) console.error("Could not close an unverified session:", signOutError);
      throw new Error("This account isn't registered for the selected school and role. Contact your school administrator.");
    }

    showMessage("Sign-in successful. Opening your account…");
    window.location.href = "./account.html";
  } catch (error) {
    console.error("Sign-in could not be completed:", error);
    showMessage(error.message || "Sign-in could not be completed. Please try again.");
  } finally {
    passwordInput.value = "";
    passwordInput.type = "password";
    passwordToggle.textContent = "Show";
    passwordToggle.setAttribute("aria-pressed", "false");
    submitButton.disabled = false;
    submitButton.firstChild.textContent = "Sign in ";
  }
});

async function loadSchools() {
  try {
    await window.shsLoadSchools(schoolSelect);
    submitButton.disabled = false;
    schoolStatus.textContent = "";
  } catch (error) {
    console.error("School selection could not be initialized:", error);
    schoolStatus.textContent = error.message;
  }
}

const schoolAdminStatus = document.querySelector("#school-admin-status");
const schoolAdminStatusText = document.querySelector("#school-admin-status-text");
const openAdminRequest = document.querySelector("#open-admin-request");
const adminRequestForm = document.querySelector("#admin-request-form");
const adminRequestStatus = document.querySelector("#admin-request-status");

async function loadSchoolAdminStatus() {
  if (!schoolAdminStatus) return;
  const schoolSlug = schoolSelect.value;
  if (!schoolSlug) {
    schoolAdminStatus.hidden = true;
    return;
  }
  const client = window.shsSupabase;
  if (!client) return;
  const { data, error } = await client.functions.invoke("school-info", {
    body: { action: "school-admin-status", school_slug: schoolSlug }
  });
  if (error || !data) {
    schoolAdminStatus.hidden = false;
    schoolAdminStatusText.textContent = "School administrator status is currently unavailable.";
    openAdminRequest.hidden = false;
    return;
  }
  schoolAdminStatus.hidden = false;
  schoolAdminStatusText.textContent = data.has_approved_admin
    ? "This school has approved administrator access."
    : "This school does not currently have approved administrator access.";
  openAdminRequest.hidden = false;
  adminRequestStatus.textContent = "";
}

openAdminRequest?.addEventListener("click", () => {
  adminRequestForm.hidden = !adminRequestForm.hidden;
});

adminRequestForm?.addEventListener("submit", async (event) => {
  event.preventDefault();
  adminRequestStatus.textContent = "";
  const client = window.shsSupabase;
  if (!client) return;
  const { error } = await client.functions.invoke("school-info", {
    body: {
      action: "submit-admin-request",
      school_slug: schoolSelect.value,
      full_name: document.querySelector("#admin-request-name").value.trim(),
      email: document.querySelector("#admin-request-email").value.trim(),
      phone: document.querySelector("#admin-request-phone").value.trim(),
      message: document.querySelector("#admin-request-message").value.trim()
    }
  });
  if (error) {
    adminRequestStatus.textContent = "Your private administrator request could not be submitted.";
    return;
  }
  adminRequestForm.reset();
  adminRequestForm.hidden = true;
  adminRequestStatus.textContent = "Request submitted privately. The approved school administration team will review it.";
});

schoolSelect?.addEventListener("change", loadSchoolAdminStatus);
loadSchools();

submitButton.addEventListener("click", async (event) => {
  event.preventDefault();
  event.stopImmediatePropagation();
  showMessage("");

  const client = window.shsSupabase;
  if (!client) {
    showMessage(window.shsSupabaseInitError?.message || "The sign-in service is unavailable.");
    return;
  }

  const schoolSlug = schoolSelect.value;
  const identity = identityInput.value.trim();
  const password = passwordInput.value;
  if (!schoolSlug || !identity || !password) {
    showMessage("Choose your school and enter your sign-in details.");
    return;
  }

  submitButton.disabled = true;
  try {
    const email = activeRole === "student"
      ? await window.shsStudentAuthEmail(schoolSlug, identity)
      : identity.toLowerCase();
    const { data, error } = await client.auth.signInWithPassword({ email, password });
    if (error) {
      throw new Error("We couldn't sign you in. Check your school, role, ID or email, and password.");
    }

    const { data: profile, error: profileError } = await client
      .from("profiles")
      .select("user_id, school_slug, role")
      .eq("user_id", data.user.id)
      .single();
    if (profileError || !profile || profile.school_slug !== schoolSlug || profile.role !== activeRole) {
      await client.auth.signOut();
      throw new Error("This account isn't registered for the selected school and role.");
    }

    showMessage("Sign-in successful. Opening your account…");
    window.location.assign("./account.html");
  } catch (error) {
    showMessage(error.message || "Sign-in could not be completed.");
  } finally {
    submitButton.disabled = false;
  }
});
