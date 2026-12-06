"use strict";
// All DOM is built with textContent (never innerHTML), so nothing from the API can inject markup.

function h(tag, props, ...kids) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (k === "class") node.className = v;
    else if (k === "text") node.textContent = v;
    else node.setAttribute(k, v);
  }
  for (const kid of kids) if (kid != null) node.append(kid);
  return node;
}

const CLAIM_NOTES = {
  iss: "Who signed the token. AWS trusts it only because we registered this issuer as an IAM OIDC provider.",
  aud: "Who the token is for. The role's trust policy requires exactly sts.amazonaws.com.",
  sub: "Who is asking: this repo and job context. The trust policy matches this exact string, so another repo, branch or environment is refused.",
  repository: "The repo that ran the workflow.",
  ref: "The branch that triggered it. The deploy role trusts refs/heads/main only.",
  sha: "The commit. It is also the image tag in ECR and the version shown above.",
  workflow: "The workflow that ran.",
  job_workflow_ref: "The exact workflow file and ref. You can pin a trust policy to it for tighter control.",
  run_id: "The Actions run. Open it to see the logs of this deploy.",
  actor: "Who triggered the run.",
  event_name: "What triggered it: push or workflow_dispatch.",
  iat: "When GitHub issued the token.",
  exp: "When the token stops being valid. It is short-lived on purpose.",
};
const CLAIM_ORDER = ["sub", "aud", "iss", "repository", "ref", "sha", "workflow", "job_workflow_ref", "run_id", "actor", "event_name", "iat", "exp"];

function fmtClaim(k, v) {
  if ((k === "iat" || k === "exp") && Number.isFinite(v)) return new Date(v * 1000).toISOString();
  return typeof v === "object" ? JSON.stringify(v) : String(v);
}

function chip(label, value) {
  return value ? h("span", { class: "chip" }, h("b", { text: label }), value) : null;
}

function renderChips(info) {
  const box = document.getElementById("chips");
  box.replaceChildren(
    ...[
      chip("pod", info.pod), chip("namespace", info.namespace), chip("serviceAccount", info.service_account),
      chip("node", info.node), chip("version", info.version),
    ].filter(Boolean),
  );
  if (info.service_account) document.getElementById("sa-name").textContent = info.service_account;
}

function renderReceipt(info) {
  const box = document.getElementById("receipt");
  const dep = info.deploy;
  if (!dep || !dep.claims) {
    box.replaceChildren(h("p", { class: "notice", text:
      "No deploy receipt. This pod was not deployed by the deploy-app workflow (or the workflow could not write " +
      "the ConfigMap), so there are no OIDC claims to show. Run deploy-app from GitHub Actions to see them." }));
    return;
  }
  const c = dep.claims;
  const rows = CLAIM_ORDER.filter((k) => k in c).map((k) => {
    let val = h("td", { class: "val", text: fmtClaim(k, c[k]) });
    // Link the run only when both parts look exactly like a GitHub repo and a numeric id.
    if (k === "run_id" && /^[\w.-]+\/[\w.-]+$/.test(c.repository || "") && /^\d+$/.test(String(c[k]))) {
      const a = h("a", { href: `https://github.com/${c.repository}/actions/runs/${c[k]}`, rel: "noopener noreferrer", text: String(c[k]) });
      val = h("td", { class: "val" }, a);
    }
    return h("tr", { class: k === "sub" ? "key" : "" }, h("th", { text: k }), val, h("td", { class: "why", text: CLAIM_NOTES[k] || "" }));
  });
  const parts = [h("table", {}, h("tbody", {}, ...rows))];
  if (c.sub) {
    parts.push(h("p", { class: "notice" },
      "The deploy role's trust policy accepts a token only if ",
      h("code", { text: "aud = sts.amazonaws.com" }), " and ", h("code", { text: "sub = " + c.sub }),
      ". That one string is the whole login."));
  }
  if (dep.aws_identity_arn) {
    parts.push(h("p", {}, "What AWS answered (", h("code", { text: "sts:GetCallerIdentity" }), "): ", h("code", { text: dep.aws_identity_arn })));
  }
  parts.push(h("p", { class: "muted", text: "Only the decoded claims are shown. The token itself was never stored." }));
  box.replaceChildren(...parts);
}

function renderCreds(info) {
  const c = info.credentials || {};
  const rows = [
    ["Credentials URL (AWS_CONTAINER_CREDENTIALS_FULL_URI)", c.container_credentials_uri || "not set",
      c.container_credentials_uri ? "Injected because a Pod Identity association exists. It points at the agent on this node." : "Without a Pod Identity association the SDK would look elsewhere, and probably find nothing."],
    ["Token file (AWS_CONTAINER_AUTHORIZATION_TOKEN_FILE)", c.container_token_file ? `${c.container_token_file} (${c.container_token_file_exists ? "exists" : "missing"})` : "not set",
      "The ServiceAccount token the SDK presents to the agent. Its contents are never shown."],
    ["SDK credential provider", c.sdk_provider || c.sdk_provider_error || "none found",
      "What boto3 actually resolved. container-role means the Pod Identity path."],
    ["Static AWS keys in the environment", c.static_keys_in_env ? "YES (unexpected)" : "none",
      "Should always be none. That is the point."],
    ["IRSA token file (AWS_WEB_IDENTITY_TOKEN_FILE)", c.irsa_token_file || "not used",
      "The older mechanism (OIDC provider per cluster). This demo uses Pod Identity instead."],
  ].map(([k, v, why]) => h("tr", {}, h("th", { text: k }), h("td", { class: "val", text: v }), h("td", { class: "why", text: why })));
  document.getElementById("creds").replaceChildren(h("table", {}, h("tbody", {}, ...rows)));
}

// ---- action cards -------------------------------------------------------------------------

const CARDS = [
  {
    id: "whoami", title: "1. Who am I?", button: "Ask AWS (sts:GetCallerIdentity)",
    intro: "Needs no permission. It shows which identity AWS sees on the other end.",
    allowed: (d) => `AWS sees the role ${d.role || "?"}, session ${d.session || "?"}. No user, no access key: the pod assumed this role through Pod Identity, and the session name is generated by EKS.`,
  },
  {
    id: "list", title: "2. List the demo bucket", button: "List objects (s3:ListBucket)",
    intro: "The role's policy allows this on one bucket.",
    allowed: (d) => `IAM allowed it: the role has s3:ListBucket on ${d.bucket}. ${d.objects.length} object(s) found.`,
  },
  {
    id: "read", title: "3. Read an object", button: "Read it (s3:GetObject)", input: "hello.txt",
    intro: "Allowed on every object in the demo bucket.",
    allowed: (d) => `IAM allowed it: the role has s3:GetObject on ${d.bucket}/*. The bytes came straight from S3 to this pod.`,
  },
  {
    id: "list-buckets", title: "4. List every bucket in the account", button: "Try s3:ListAllMyBuckets",
    intro: "Not in the policy. Expect a refusal.",
    denied: "Refused, as designed. IAM is deny by default: nothing in the role's policy allows this call. Read the message: it names the exact role and action.",
  },
  {
    id: "put", title: "5. Write to the demo bucket", button: "Try s3:PutObject",
    intro: "The role may read but not write, even in its own bucket.",
    denied: "Refused, as designed. The policy grants s3:GetObject and s3:ListBucket only. Being able to read a bucket does not imply being able to write to it.",
  },
  {
    id: "other-bucket", title: "6. Peek at the Terraform state bucket", button: "Try another bucket",
    intro: "A real bucket in this same account that holds Terraform state. The role's reach is one bucket wide.",
    denied: "Refused, as designed. If this pod were compromised, the damage would stop at the demo bucket. Least privilege limits the blast radius.",
  },
];

function buildCard(spec) {
  const result = h("div", { class: "result" });
  const input = spec.input ? h("input", { type: "text", value: spec.input, "aria-label": "object key", maxlength: "200" }) : null;
  const btn = h("button", { text: spec.button });
  const card = h("div", { class: "card" }, h("h4", { text: spec.title }), h("p", { class: "muted", text: spec.intro }),
    h("div", { class: "row" }, btn, input), result);
  const run = async () => {
    btn.disabled = true;
    result.replaceChildren(h("p", { class: "muted", text: "Calling AWS..." }));
    try {
      const body = input ? { key: input.value } : {};
      const resp = await fetch(`/api/action/${spec.id}`, {
        method: "POST", headers: { "Content-Type": "application/json", "X-Requested-With": "demo" }, body: JSON.stringify(body),
      });
      renderResult(spec, result, await resp.json());
    } catch (err) {
      result.replaceChildren(h("p", { class: "notice", text: "The page could not reach the app: " + err }));
    } finally {
      btn.disabled = false;
    }
  };
  btn.addEventListener("click", run);
  return { node: card, run };
}

function renderResult(spec, box, r) {
  const matched = r.outcome === r.expect;
  const badge = h("span", { class: `badge ${r.outcome}`, text: r.outcome.toUpperCase() });
  const verdict = r.outcome === "error" ? "Something else went wrong (not an IAM decision)." : matched ? "As expected." : "Not what the policy should do. Check the role's policy.";
  const head = h("p", {}, badge, h("span", { class: "expect", text: `${r.call}. ${verdict}` }));
  let body;
  if (r.outcome === "allowed") body = h("pre", { text: JSON.stringify(r.data, null, 2) });
  else body = h("pre", { text: `${r.error}\n${r.message}` });
  let what = "";
  if (r.outcome === "allowed" && spec.allowed) what = spec.allowed(r.data);
  else if (r.outcome === "denied") what = spec.denied || "Refused by IAM.";
  else if (r.outcome === "error") what = "If this says NoCredentialsError, the pod has no Pod Identity association (enable the demo and re-apply). If NoSuchKey, that object does not exist.";
  box.replaceChildren(head, body, what ? h("p", { class: "what" }, h("b", { text: "What happened: " }), what) : null);
}

async function main() {
  const cards = CARDS.map(buildCard);
  document.getElementById("cards").replaceChildren(...cards.map((c) => c.node));
  const all = document.getElementById("run-all");
  all.addEventListener("click", async () => {
    all.disabled = true;
    for (const c of cards) await c.run();
    all.disabled = false;
  });
  try {
    const info = await (await fetch("/api/info")).json();
    renderChips(info);
    renderReceipt(info);
    renderCreds(info);
  } catch (err) {
    document.getElementById("receipt").replaceChildren(h("p", { class: "notice", text: "Could not load /api/info: " + err }));
  }
}
main();
