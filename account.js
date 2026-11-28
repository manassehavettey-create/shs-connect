const accountStatus = document.querySelector("#account-status");
const accountDetails = document.querySelector("#account-details");
const accountNext = document.querySelector("#account-next");
const signOutButton = document.querySelector("#sign-out");
const retryButton = document.querySelector("#retry-sign-in");

function showAccountError(message) {
  accountStatus.textContent = message;
  accountStatus.classList.add("error");
  retryButton.hidden = false;
}

async function loadAccount() {
  const client = window.shsSupabase;
  if (!client) {
    showAccountError(window.shsSupabaseInitError?.message || "The account service is unavailable. Check your internet connection and reload.");
    return;
  }

  const { data: sessionData, error: sessionError } = await client.auth.getSession();
  if (sessionError) {
    console.error("Could not check the current sign-in:", sessionError);
    showAccountError("We couldn't check your sign-in. Please return to the sign-in page and try again.");
    return;
  }

  if (!sessionData.session) {
    window.location.replace("index.html");
    return;
  }

  const userId = sessionData.session.user.id;
  const { data: profile, error: profileError } = await client
    .from("profiles")
    .select("display_name, school_slug, role, class_year, index_number")
    .eq("user_id", userId)
    .single();

  if (profileError || !profile) {
    if (profileError) console.error("Could not load the signed-in profile:", profileError);
    showAccountError("We couldn't verify your school membership. Contact your school administrator.");
    return;
  }

  const { data: school, error: schoolError } = await client
    .from("schools")
    .select("name")
    .eq("slug", profile.school_slug)
    .single();

  if (schoolError || !school) {
    if (schoolError) console.error("Could not load the school name:", schoolError);
    showAccountError("Your account is signed in, but its school is unavailable. Contact the school administrator.");
    return;
  }

  document.querySelector("#account-heading").textContent = `Welcome, ${profile.display_name}`;
  document.querySelector("#profile-name").textContent = profile.display_name;
  document.querySelector("#profile-school").textContent = school.name;
  document.querySelector("#profile-role").textContent =
    profile.role === "school_admin" ? "School administrator" :
    profile.role === "teacher" ? "Teacher" : "Student";
  if (profile.role === "student") {
    document.querySelector("#profile-class").textContent = profile.class_year.toUpperCase();
    document.querySelector("#class-row").hidden = false;
    if (profile.index_number) {
      document.querySelector("#profile-index-number").textContent = profile.index_number;
      document.querySelector("#index-number-row").hidden = false;
    }
  }

  accountStatus.textContent = "Your account is signed in and your school membership is verified.";
  accountDetails.hidden = false;
  accountNext.hidden = false;
  signOutButton.disabled = false;

  if (profile.role === "school_admin") {
    const { data: adminData, error: adminError } = await client.functions.invoke("school-admin", {
      body: { action: "list-schools" }
    });

    if (adminError) {
      console.error("Could not check school administrator access:", adminError);
    } else if (adminData && Array.isArray(adminData.schools) && adminData.schools.length > 0) {
      document.querySelector("#school-admin-tools").hidden = false;
    }
  }

  accountStatus.textContent = "Your account is signed in and your school membership is verified.";
  accountDetails.hidden = false;
  accountNext.hidden = false;
  signOutButton.disabled = false;
}

signOutButton.addEventListener("click", async () => {
  signOutButton.disabled = true;
  const { error } = await window.shsSupabase.auth.signOut();
  if (error) {
    console.error("Could not sign out:", error);
    accountStatus.textContent = "Sign-out failed. Please try again.";
    signOutButton.disabled = false;
    return;
  }

  window.location.replace("index.html");
});

retryButton.addEventListener("click", () => {
  window.location.replace("index.html");
});

loadAccount().catch((error) => {
  console.error("Could not load the account page:", error);
  showAccountError("We couldn't load your account. Please return to sign in and try again.");
});
