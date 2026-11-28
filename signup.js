const roleButtons = document.querySelectorAll(".role-option");
const studentFields = document.querySelector("#student-fields");
const teacherFields = document.querySelector("#teacher-fields");
const registrationCodeLabel = document.querySelector("#registration-code-label");
const signupForm = document.querySelector("#signup-form");
const passwordInput = document.querySelector("#password");
const confirmPasswordInput = document.querySelector("#confirm-password");
const formMessage = document.querySelector("#form-message");
const schoolStatus = document.querySelector("#school-status");
const schoolSelect = document.querySelector("#school");
const submitButton = document.querySelector("#signup-submit");
let activeRole = "student";

function setRole(role) {
  activeRole = role;
  const isTeacher = role === "teacher";
  const isSchoolAdmin = role === "school_admin";
  const isStaff = isTeacher || isSchoolAdmin;
  roleButtons.forEach((button) => {
    const selected = button.dataset.role === role;
    button.classList.toggle("selected", selected);
    button.setAttribute("aria-pressed", String(selected));
  });

  studentFields.hidden = isStaff;
  teacherFields.hidden = !isStaff;
  studentFields.querySelectorAll("input, select").forEach((input) => {
    input.disabled = isStaff;
    input.required = !isStaff;
  });
  teacherFields.querySelectorAll("input").forEach((input) => {
    input.disabled = !isStaff;
    input.required = isStaff;
  });
  const staffEmailLabel = document.querySelector("#teacher-fields label");
  if (staffEmailLabel) {
    staffEmailLabel.textContent = isSchoolAdmin ? "Administrator email" : "School email";
  }
  const staffEmailInput = document.querySelector("#teacher-email");
  if (staffEmailInput) {
    staffEmailInput.placeholder = isSchoolAdmin ? "admin@school.edu.gh" : "name@school.edu.gh";
  }
  registrationCodeLabel.textContent = isStaff ? "School invitation code" : "Student registration code";
  formMessage.textContent = "";
}

function setPasswordTogglesHidden() {
  document.querySelectorAll("[data-toggle-password]").forEach((button) => {
    const input = document.getElementById(button.dataset.togglePassword);
    input.type = "password";
    button.textContent = "Show";
    button.setAttribute("aria-pressed", "false");
  });
}

roleButtons.forEach((button) => {
  button.addEventListener("click", () => {
    if (button.dataset.role === "student") {
      window.location.assign("indexing.html");
      return;
    }
    setRole(button.dataset.role);
  });
});

document.querySelectorAll("[data-toggle-password]").forEach((button) => {
  button.addEventListener("click", () => {
    const input = document.getElementById(button.dataset.togglePassword);
    const revealPassword = input.type === "password";
    input.type = revealPassword ? "text" : "password";
    button.textContent = revealPassword ? "Hide" : "Show";
    button.setAttribute("aria-pressed", String(revealPassword));
  });
});

signupForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  formMessage.textContent = "";

  if (passwordInput.value !== confirmPasswordInput.value) {
    formMessage.textContent = "The passwords don't match. Please check and try again.";
    passwordInput.value = "";
    confirmPasswordInput.value = "";
    confirmPasswordInput.focus();
    return;
  }

  const client = window.shsSupabase;
  if (!client) {
    formMessage.textContent = window.shsSupabaseInitError?.message || "The account service is unavailable. Check your internet connection and reload.";
    return;
  }

  const identity = activeRole === "student"
    ? document.querySelector("#student-id").value.trim()
    : document.querySelector("#teacher-email").value.trim().toLowerCase();
  const registrationCode = document.querySelector("#registration-code").value.trim();
  const payload = {
    school_slug: schoolSelect.value,
    role: activeRole,
    full_name: document.querySelector("#full-name").value.trim(),
    identity,
    class_year: activeRole === "student" ? document.querySelector("#class-year").value : null,
    registration_code: registrationCode,
    password: passwordInput.value
  };

  submitButton.disabled = true;
  submitButton.firstChild.textContent = "Creating account… ";

  try {
    const { error } = await client.functions.invoke("register-account", { body: payload });
    if (error) {
      let detail = "Registration couldn't be completed. Check your details and school code, or contact your school administrator.";
      if (error.context && typeof error.context.json === "function") {
        if (error.context.status === 404) {
          detail = "The account registration service isn't deployed. Ask the site administrator to deploy register-account.";
        } else {
          try {
            const response = await error.context.json();
            if (response && typeof response.error === "string") detail = response.error;
          } catch (parseError) {
            console.error("Could not read the registration response:", parseError);
          }
        }
      }
      console.error("Registration failed:", error);
      throw new Error(detail);
    }

    const email = activeRole === "student"
      ? await window.shsStudentAuthEmail(payload.school_slug, identity)
      : identity;
    const { data, error: signInError } = await client.auth.signInWithPassword({
      email,
      password: payload.password
    });

    if (signInError) {
      console.error("The account was created but automatic sign-in failed:", signInError);
      signupForm.reset();
      setRole("student");
      setPasswordTogglesHidden();
      formMessage.textContent = "Your account was created. Sign in with your new details; if that doesn't work, contact your school administrator.";
      return;
    }

    if (!data.user) {
      throw new Error("Your account may have been created, but we couldn't start a session. Try signing in.");
    }

    window.location.assign("account.html");
  } catch (error) {
    console.error("Account creation could not be completed:", error);
    formMessage.textContent = error.message || "Account creation couldn't be completed. Please try again.";
  } finally {
    passwordInput.value = "";
    confirmPasswordInput.value = "";
    setPasswordTogglesHidden();
    submitButton.disabled = false;
    submitButton.firstChild.textContent = "Create account ";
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

setRole("teacher");
loadSchools();
