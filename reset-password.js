const requestForm = document.querySelector("#request-reset-form");
const updateForm = document.querySelector("#update-password-form");
const schoolSelect = document.querySelector("#reset-school");
const requestMessage = document.querySelector("#request-reset-message");
const updateMessage = document.querySelector("#update-password-message");

async function loadSchools() {
  if (!window.shsLoadSchools) return;
  try {
    await window.shsLoadSchools(schoolSelect);
  } catch (error) {
    requestMessage.textContent = error.message;
  }
}

window.addEventListener("DOMContentLoaded", async () => {
  await loadSchools();
  const client = window.shsSupabase;
  if (!client) return;

  const { data } = await client.auth.getSession();
  if (data.session) {
    requestForm.hidden = true;
    updateForm.hidden = false;
  }
});

requestForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  requestMessage.textContent = "";
  const client = window.shsSupabase;
  if (!client) return;
  const email = document.querySelector("#reset-email").value.trim();
  const { error } = await client.auth.resetPasswordForEmail(email, {
    redirectTo: `${window.location.origin}${window.location.pathname}`
  });
  requestMessage.textContent = error
    ? "A recovery link could not be sent. Check the email and contact your school administrator."
    : "If the email belongs to an account, a recovery link has been sent.";
});

updateForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  updateMessage.textContent = "";
  const password = document.querySelector("#new-password").value;
  const confirm = document.querySelector("#confirm-new-password").value;
  if (password !== confirm) {
    updateMessage.textContent = "The passwords do not match.";
    return;
  }
  const client = window.shsSupabase;
  if (!client) return;
  const { error } = await client.auth.updateUser({ password });
  if (error) {
    updateMessage.textContent = "Your password could not be updated. Request a new recovery link.";
    return;
  }
  updateForm.reset();
  updateMessage.textContent = "Password updated. You can now sign in.";
});
