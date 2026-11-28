const indexingForm = document.querySelector("#indexing-form");
const formMessage = document.querySelector("#form-message");
const schoolStatus = document.querySelector("#school-status");
const schoolSelect = document.querySelector("#school");
const submitButton = document.querySelector("#indexing-submit");
const passwordInput = document.querySelector("#password");
const confirmPasswordInput = document.querySelector("#confirm-password");
const indexResult = document.querySelector("#index-result");

document.querySelectorAll("[data-toggle-password]").forEach((button) => {
  button.addEventListener("click", () => {
    const input = document.getElementById(button.dataset.togglePassword);
    const revealPassword = input.type === "password";
    input.type = revealPassword ? "text" : "password";
    button.textContent = revealPassword ? "Hide" : "Show";
    button.setAttribute("aria-pressed", String(revealPassword));
  });
});

indexingForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  formMessage.textContent = "";

  if (passwordInput.value !== confirmPasswordInput.value) {
    formMessage.textContent = "The passwords don't match. Please check and try again.";
    passwordInput.value = "";
    confirmPasswordInput.value = "";
    passwordInput.focus();
    return;
  }

  const client = window.shsSupabase;
  if (!client) {
    formMessage.textContent = window.shsSupabaseInitError?.message || "The account service is unavailable. Check your internet connection and reload.";
    return;
  }

  const payload = {
    school_slug: schoolSelect.value,
    role: "student",
    full_name: document.querySelector("#full-name").value.trim(),
    identity: document.querySelector("#school-student-number").value.trim(),
    class_year: document.querySelector("#class-year").value,
    student_email: document.querySelector("#student-email").value.trim(),
    parent_phone: document.querySelector("#parent-phone").value.trim(),
    registration_code: document.querySelector("#registration-code").value.trim(),
    password: passwordInput.value
  };

  submitButton.disabled = true;
  submitButton.firstChild.textContent = "Checking details… ";

  try {
    const { data, error } = await client.functions.invoke("register-account", { body: payload });
    if (error) {
      let detail = "Index registration couldn't be completed. Check your details and school code, or contact your school administrator.";
      if (error.context && typeof error.context.json === "function") {
        if (error.context.status === 404) {
          detail = "The account registration service isn't deployed. Ask the site administrator to deploy register-account.";
        } else {
          try {
            const response = await error.context.json();
            if (response && typeof response.error === "string") detail = response.error;
          } catch (parseError) {
            console.error("Could not read the index registration response:", parseError);
          }
        }
      }
      console.error("Index registration failed:", error);
      throw new Error(detail);
    }

    if (!data || typeof data.index_number !== "string") {
      throw new Error("Your account may have been created, but the index number wasn't returned. Contact your school administrator before trying again.");
    }

    document.querySelector("#issued-index-number").textContent = data.index_number;
    indexingForm.reset();
    indexingForm.hidden = true;
    indexResult.hidden = false;
  } catch (error) {
    console.error("Index registration could not be completed:", error);
    formMessage.textContent = error.message || "Index registration couldn't be completed. Please try again.";
  } finally {
    passwordInput.value = "";
    confirmPasswordInput.value = "";
    document.querySelectorAll("[data-toggle-password]").forEach((button) => {
      document.getElementById(button.dataset.togglePassword).type = "password";
      button.textContent = "Show";
      button.setAttribute("aria-pressed", "false");
    });
    submitButton.disabled = false;
    submitButton.firstChild.textContent = "Get my index number ";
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

loadSchools();
