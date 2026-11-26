// Parses the body of an Issue Form ("### Label\n\nvalue" blocks) into step outputs.
// Input: env ISSUE_BODY. Output: one key=value line per field in $GITHUB_OUTPUT.
const fs = require("fs");

// Issue form label -> output key (must match .github/ISSUE_TEMPLATE/new-pcf-repo.yml)
const FIELDS = {
  "Repository name": "repo_name",
  "Repository description": "repo_description",
  "Publisher (unique name)": "publisher_name",
  "Publisher prefix (only for a NEW publisher)": "publisher_prefix",
  "Publisher display name (only for a NEW publisher)": "publisher_display_name",
  "Control namespace": "namespace",
  "Solution unique name": "solution_name",
  "Control name (optional)": "control_name",
};

const body = (process.env.ISSUE_BODY || "").replace(/\r\n/g, "\n");
const values = Object.fromEntries(Object.values(FIELDS).map((k) => [k, ""]));

for (const block of body.split(/^### /m).slice(1)) {
  const nl = block.indexOf("\n");
  const label = (nl === -1 ? block : block.slice(0, nl)).trim();
  const key = FIELDS[label];
  if (!key) continue;
  let value = nl === -1 ? "" : block.slice(nl + 1).trim();
  if (value === "_No response_") value = "";
  // Outputs are single-line: collapse whitespace/newlines.
  values[key] = value.replace(/\s+/g, " ").trim();
}

const out = Object.entries(values).map(([k, v]) => `${k}=${v}`).join("\n") + "\n";
fs.appendFileSync(process.env.GITHUB_OUTPUT || "/dev/stdout", out);
for (const [k, v] of Object.entries(values)) console.log(`${k}: ${v || "(empty)"}`);
