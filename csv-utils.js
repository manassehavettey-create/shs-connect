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

window.shsCsv = Object.freeze({ parse: parseCsv, normalizeClassYear });
