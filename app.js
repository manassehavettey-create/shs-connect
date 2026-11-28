const viewContent = document.querySelector("#view-content");
const schoolSelect = document.querySelector("#school-select");
const navItems = document.querySelectorAll(".nav-item");
let activeView = "overview";
let activeProfile = null;
let activeSchool = null;
let activeClasses = [];
let activeClassId = null;

function escapeHtml(value) {
  return String(value ?? "").replace(/[&<>"']/g, (char) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#039;"
  })[char]);
}

function showStatus(message) {
  viewContent.innerHTML = `<div class="empty-state"><strong>${escapeHtml(message)}</strong></div>`;
}

async function getProfile(client, userId) {
  const { data, error } = await client
    .from("profiles")
    .select("user_id, school_slug, role, display_name, class_year")
    .eq("user_id", userId)
    .single();
  if (error) throw error;
  return data;
}

async function loadClasses(client) {
  if (activeProfile.role === "teacher" || activeProfile.role === "school_admin") {
    const { data, error } = await client
      .from("classes")
      .select("id, name, section, class_year")
      .eq("school_slug", activeProfile.school_slug)
      .eq("created_by", activeProfile.user_id)
      .order("name");
    if (error) throw error;
    return data || [];
  }

  const { data: memberships, error: membershipError } = await client
    .from("class_members")
    .select("class_id")
    .eq("student_user_id", activeProfile.user_id)
    .eq("school_slug", activeProfile.school_slug);
  if (membershipError) throw membershipError;
  const classIds = (memberships || []).map((membership) => membership.class_id);
  if (classIds.length === 0) return [];

  const { data, error } = await client
    .from("classes")
    .select("id, name, section, class_year")
    .eq("school_slug", activeProfile.school_slug)
    .in("id", classIds)
    .order("name");
  if (error) throw error;
  return data || [];
}

async function loadView(client) {
  if (!activeClassId) {
    showStatus("No class has been assigned to this account yet.");
    return;
  }

  if (activeView === "lessons") {
    const { data, error } = await client
      .from("learning_materials")
      .select("title, description, kind, file_path, external_url, published_at")
      .eq("class_id", activeClassId)
      .eq("is_published", true)
      .order("published_at", { ascending: false });
    if (error) throw error;
    viewContent.innerHTML = `
      <div class="section-heading"><h3>Lessons & resources</h3></div>
      ${(data || []).length
        ? `<div class="lesson-list">${data.map((item) => `
          <div class="lesson-card">
            <span class="file-icon ${escapeHtml(item.kind)}">${escapeHtml(item.kind?.slice(0, 2).toUpperCase() || "DOC")}</span>
            <span class="lesson-info"><strong>${escapeHtml(item.title)}</strong><small>${escapeHtml(item.description || item.kind || "Class resource")}</small></span>
          </div>`).join("")}</div>`
        : '<div class="empty-state"><strong>No published lessons yet.</strong></div>'}`;
  } else if (activeView === "assignments") {
    const { data, error } = await client
      .from("assignments")
      .select("id, title, description, due_at")
      .eq("class_id", activeClassId)
      .eq("is_published", true)
      .order("due_at", { ascending: true });
    if (error) throw error;
    viewContent.innerHTML = `
      <div class="section-heading"><h3>Assignments</h3></div>
      ${(data || []).length
        ? `<div class="task-list">${data.map((item) => `
          <div class="task-card">
            <strong>${escapeHtml(item.title)}</strong>
            <small>${escapeHtml(item.description || "No instructions")}</small>
            ${item.due_at ? `<small>Due ${escapeHtml(new Date(item.due_at).toLocaleString())}</small>` : ""}
          </div>`).join("")}</div>`
        : '<div class="empty-state"><strong>No assignments yet.</strong></div>'}`;
  } else if (activeView === "announcements") {
    const { data, error } = await client
      .from("announcements")
      .select("title, body, published_at")
      .eq("class_id", activeClassId)
      .order("published_at", { ascending: false });
    if (error) throw error;
    viewContent.innerHTML = `
      <div class="section-heading"><h3>Announcements</h3></div>
      ${(data || []).length
        ? data.map((item) => `<div class="announcement"><span class="announcement-icon">✦</span><div><strong>${escapeHtml(item.title)}</strong><p>${escapeHtml(item.body)}</p></div></div>`).join("")
        : '<div class="empty-state"><strong>No announcements yet.</strong></div>'}`;
  } else if (activeView === "grades") {
    if (activeProfile.role === "teacher" || activeProfile.role === "school_admin") {
      showStatus("Grade entry tools are available to authorized class teachers.");
      return;
    }
    const { data, error } = await client
      .from("grade_entries")
      .select("title, score, max_score, grade, recorded_at")
      .eq("class_id", activeClassId)
      .eq("student_user_id", activeProfile.user_id)
      .order("recorded_at", { ascending: false });
    if (error) throw error;
    viewContent.innerHTML = `
      <div class="section-heading"><h3>My progress</h3></div>
      ${(data || []).length
        ? data.map((item) => `<div class="grade-row"><span>${escapeHtml(item.title)}</span><strong>${escapeHtml(item.score)}${item.max_score ? ` / ${escapeHtml(item.max_score)}` : ""}${item.grade ? ` (${escapeHtml(item.grade)})` : ""}</strong></div>`).join("")
        : '<div class="empty-state"><strong>No grades have been recorded yet.</strong></div>'}`;
  } else if (activeView === "attendance") {
    if (activeProfile.role === "teacher" || activeProfile.role === "school_admin") {
      const { data, error } = await client
        .from("attendance_requests")
        .select("id, attendance_date, status, note, submitted_at, student_user_id")
        .eq("class_id", activeClassId)
        .eq("status", "pending")
        .order("submitted_at", { ascending: false });
      if (error) throw error;
      viewContent.innerHTML = `
        <div class="section-heading"><h3>Pending attendance</h3></div>
        ${(data || []).length
          ? `<div class="task-list">${data.map((item) => `
            <div class="task-card attendance-card" data-attendance-id="${escapeHtml(item.id)}">
              <strong>${escapeHtml(new Date(`${item.attendance_date}T12:00:00`).toLocaleDateString())}</strong>
              <small>Student presence submitted ${escapeHtml(new Date(item.submitted_at).toLocaleString())}</small>
              ${item.note ? `<small>${escapeHtml(item.note)}</small>` : ""}
              <div class="attendance-actions">
                <button type="button" data-attendance-action="approved" data-attendance-id="${escapeHtml(item.id)}">Approve</button>
                <button type="button" data-attendance-action="rejected" data-attendance-id="${escapeHtml(item.id)}">Reject</button>
              </div>
            </div>`).join("")}</div>`
          : '<div class="empty-state"><strong>No attendance requests are pending.</strong></div>'}`;
    } else {
      const today = new Intl.DateTimeFormat("en-CA", {
        timeZone: "Africa/Accra",
        year: "numeric",
        month: "2-digit",
        day: "2-digit"
      }).format(new Date()).replace(/\//g, "-");
      const { data, error } = await client
        .from("attendance_requests")
        .select("attendance_date, status, submitted_at, reviewed_at")
        .eq("class_id", activeClassId)
        .eq("student_user_id", activeProfile.user_id)
        .order("attendance_date", { ascending: false });
      if (error) throw error;
      const approved = (data || []).filter((item) => item.status === "approved").length;
      const total = (data || []).length;
      viewContent.innerHTML = `
        <div class="section-heading"><h3>Attendance</h3></div>
        <form id="attendance-form" class="attendance-submit">
          <label for="attendance-date">Date</label>
          <input id="attendance-date" type="date" value="${today}" max="${today}" required>
          <label for="attendance-note">Note (optional)</label>
          <input id="attendance-note" type="text" maxlength="500" placeholder="Example: Present for first lesson">
          <button class="primary-button" type="submit">Submit presence</button>
          <p id="attendance-message" class="picker-hint" aria-live="polite"></p>
        </form>
        <div class="grade-row"><span>Approved attendance</span><strong>${approved}${total ? ` / ${total}` : ""}</strong></div>
        ${(data || []).length
          ? `<div class="task-list">${data.map((item) => `
            <div class="task-card">
              <strong>${escapeHtml(new Date(`${item.attendance_date}T12:00:00`).toLocaleDateString())}</strong>
              <small>Status: ${escapeHtml(item.status)}</small>
            </div>`).join("")}</div>`
          : '<div class="empty-state"><strong>No attendance requests submitted yet.</strong></div>'}`;
    }
  } else if (activeView === "quizzes") {
    const { data, error } = await client
      .from("quizzes")
      .select("title, description")
      .eq("class_id", activeClassId)
      .eq("is_published", true)
      .order("created_at", { ascending: false });
    if (error) throw error;
    viewContent.innerHTML = `
      <div class="section-heading"><h3>Practice quizzes</h3></div>
      ${(data || []).length
        ? data.map((item) => `<div class="quiz-card"><h3>${escapeHtml(item.title)}</h3><p>${escapeHtml(item.description || "")}</p></div>`).join("")
        : '<div class="empty-state"><strong>No published quizzes yet.</strong></div>'}`;
  } else {
    viewContent.innerHTML = `
      <div class="announcement"><span class="announcement-icon">✦</span><div><strong>${escapeHtml(activeClasses.find((item) => item.id === activeClassId)?.name || "Your class")}</strong><p>Use the sections to open current lessons, assignments, quizzes, grades, and announcements.</p></div></div>
      <div class="stat-grid">
        <div class="stat-card"><div class="stat-top"><span>Active class</span><span class="stat-icon">▦</span></div><strong class="stat-value">${escapeHtml(activeClasses.length)}</strong></div>
        <div class="stat-card"><div class="stat-top"><span>School</span><span class="stat-icon">⌂</span></div><strong class="stat-value">${escapeHtml(activeSchool?.name || "")}</strong></div>
      </div>`;
  }
}

async function initialize() {
  const client = window.shsSupabase;
  if (!client) {
    showStatus("The account service could not be loaded.");
    return;
  }
  const { data: sessionData, error: sessionError } = await client.auth.getSession();
  if (sessionError || !sessionData.session) {
    window.location.replace("index.html");
    return;
  }

  try {
    activeProfile = await getProfile(client, sessionData.session.user.id);
    const { data: school, error: schoolError } = await client
      .from("schools")
      .select("slug, name, region")
      .eq("slug", activeProfile.school_slug)
      .single();
    if (schoolError) throw schoolError;
    activeSchool = school;

    document.querySelector("#school-name").textContent = school.name;
    document.querySelector("#footer-school").textContent = school.name;
    document.querySelector("#school-monogram").textContent = school.name.split(/\s+/).slice(0, 2).map((word) => word[0]).join("").toUpperCase();
    document.querySelector("#greeting").textContent = `Good morning, ${activeProfile.display_name}`;
    document.querySelector("#profile-button").textContent = activeProfile.display_name.split(/\s+/).slice(0, 2).map((word) => word[0]).join("").toUpperCase();
    document.querySelector("#class-line").textContent = activeProfile.class_year ? activeProfile.class_year.toUpperCase() : "School account";

    while (schoolSelect.options.length) schoolSelect.remove(0);
    const option = document.createElement("option");
    option.value = school.slug;
    option.textContent = school.name;
    schoolSelect.append(option);

    activeClasses = await loadClasses(client);
    if (activeClasses.length) {
      activeClassId = activeClasses[0].id;
      document.querySelector("#class-line").textContent = `${activeClasses[0].class_year.toUpperCase()} · ${activeClasses[0].name}${activeClasses[0].section ? ` ${activeClasses[0].section}` : ""}`;
    }
    await loadView(client);
  } catch (error) {
    console.error("Could not initialize the portal:", error);
    showStatus("Your portal could not be loaded. Contact your school administrator.");
  }
}

navItems.forEach((button) => {
  button.addEventListener("click", async () => {
    activeView = button.dataset.view;
    navItems.forEach((item) => item.classList.toggle("active", item === button));
    try {
      await loadView(window.shsSupabase);
    } catch (error) {
      console.error("Could not load portal view:", error);
      showStatus("This section could not be loaded.");
    }
  });
});

viewContent.addEventListener("submit", async (event) => {
  const form = event.target.closest("#attendance-form");
  if (!form) return;
  event.preventDefault();
  const message = document.querySelector("#attendance-message");
  message.textContent = "";
  const attendanceDate = document.querySelector("#attendance-date").value;
  const note = document.querySelector("#attendance-note").value.trim();
  const client = window.shsSupabase;
  if (!client || !activeClassId) return;
  const { error } = await client
    .from("attendance_requests")
    .insert({
      class_id: activeClassId,
      school_slug: activeProfile.school_slug,
      student_user_id: activeProfile.user_id,
      attendance_date: attendanceDate,
      status: "pending",
      note: note || null
    });
  if (error) {
    console.error("Could not submit attendance:", error);
    message.textContent = error.code === "23505"
      ? "You already submitted attendance for this date."
      : "Attendance could not be submitted.";
    return;
  }
  message.textContent = "Attendance submitted. Your teacher must approve it.";
  await loadView(client);
});

viewContent.addEventListener("click", async (event) => {
  const button = event.target.closest("[data-attendance-action]");
  if (!button) return;
  const client = window.shsSupabase;
  if (!client) return;
  button.disabled = true;
  const { error } = await client
    .from("attendance_requests")
    .update({
      status: button.dataset.attendanceAction,
      reviewed_by: activeProfile.user_id,
      reviewed_at: new Date().toISOString()
    })
    .eq("id", button.dataset.attendanceId)
    .eq("class_id", activeClassId)
    .eq("status", "pending");
  if (error) {
    console.error("Could not review attendance:", error);
    showStatus("The attendance request could not be reviewed.");
    return;
  }
  await loadView(client);
});

initialize();
