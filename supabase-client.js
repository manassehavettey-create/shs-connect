(function () {
  const projectUrl = "https://dnsbekdpzsylgyfycusk.supabase.co";
  const publishableKey = "sb_publishable_ThyuZPrVqOc6VWllU-OXOQ_K_HkbsEP";

  if (!window.supabase || typeof window.supabase.createClient !== "function") {
    window.shsSupabase = null;
    window.shsSupabaseInitError = new Error("Supabase's browser library did not load. Check your internet connection and reload.");
    return;
  }

  window.shsSupabase = window.supabase.createClient(projectUrl, publishableKey, {
    auth: {
      autoRefreshToken: true,
      detectSessionInUrl: true,
      persistSession: true
    }
  });

  window.shsLoadSchools = async function (select) {
    if (!window.shsSupabase) {
      throw window.shsSupabaseInitError || new Error("Supabase is not available.");
    }

    const { data, error } = await window.shsSupabase
      .from("schools")
      .select("slug, name, region")
      .eq("is_active", true)
      .order("name");

    if (error) {
      console.error("Could not load schools:", error);
      throw new Error("Could not load schools. Run the latest supabase/setup.sql in your Supabase SQL Editor, then reload.");
    }

    if (!data || data.length === 0) {
      throw new Error("No active schools are loaded yet. Run the latest supabase/setup.sql in your Supabase SQL Editor.");
    }

    while (select.options.length > 1) {
      select.remove(1);
    }

    data.forEach((school) => {
      const option = document.createElement("option");
      option.value = school.slug;
      option.textContent = school.region ? `${school.name} — ${school.region}` : school.name;
      select.append(option);
    });
  };

  window.shsStudentAuthEmail = async function (schoolSlug, indexNumber) {
    if (!window.crypto || !window.crypto.subtle) {
      throw new Error("This browser cannot securely prepare a student sign-in. Use a current browser over HTTPS or localhost.");
    }

    const normalizedIndexNumber = indexNumber.trim().toLowerCase();
    const source = new TextEncoder().encode(`${schoolSlug}:${normalizedIndexNumber}`);
    const digest = await window.crypto.subtle.digest("SHA-256", source);
    const hash = Array.from(new Uint8Array(digest))
      .map((byte) => byte.toString(16).padStart(2, "0"))
      .join("");

    return `student-${hash}@students.shsconnect.invalid`;
  };
})();
