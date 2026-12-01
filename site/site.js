// getgrepp.app: theme toggle, header rule, scroll reveals, and "try the format": the log's
// own line format parsed in the browser, as the app reads it (LiftLog/Core/WorkoutParser.swift),
// with the estimated 1RM per day as Trends draws it. Everything on the page works without this.
(() => {
  const root = document.documentElement;
  root.classList.add("js");

  // ---- theme ----
  document.querySelector("[data-theme-toggle]")?.addEventListener("click", () => {
    const dark = root.dataset.theme ? root.dataset.theme === "dark" : matchMedia("(prefers-color-scheme: dark)").matches;
    root.dataset.theme = dark ? "light" : "dark";
    try { localStorage.setItem("grepp-theme", root.dataset.theme); } catch (e) {}
  });

  // ---- header rule once scrolled ----
  const header = document.querySelector(".site-header");
  const onScroll = () => header?.classList.toggle("scrolled", scrollY > 8);
  addEventListener("scroll", onScroll, { passive: true }); onScroll();

  // ---- reveals ----
  if ("IntersectionObserver" in window) {
    const io = new IntersectionObserver((es) => es.forEach((e) => {
      if (e.isIntersecting) { e.target.classList.add("in"); io.unobserve(e.target); }
    }), { rootMargin: "0px 0px -8% 0px" });
    document.querySelectorAll(".reveal").forEach((el) => io.observe(el));
  } else {
    document.querySelectorAll(".reveal").forEach((el) => el.classList.add("in"));
  }

  // ---- try the format ----
  const input = document.getElementById("log");
  const out = document.querySelector("[data-try-out]");
  if (!input || !out) return;

  const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  const fmt = (n) => (Math.round(n * 10) / 10).toString();
  // "bench", "Bench press" and "bench-press" are one lift, as in the app.
  const key = (name) => name.toLowerCase().replace(/[\s_]+/g, "-").replace(/-press$/, "");

  // One token: 100x5, bwx8, bw+10x6. Returns { load, reps, bw } or null.
  const token = (t) => {
    const m = /^(bw(?:\+(\d+(?:\.\d+)?))?|\d+(?:\.\d+)?)x(\d+)$/i.exec(t);
    if (!m) return null;
    const bw = m[1].toLowerCase().startsWith("bw");
    return { bw, load: bw ? Number(m[2] || 0) : Number(m[1]), reps: Number(m[3]) };
  };

  // Epley, trusted to twelve reps and no further.
  const e1rm = (s) => (s.reps > 12 ? null : s.reps === 1 ? s.load : s.load * (1 + s.reps / 30));

  const render = () => {
    const lifts = new Map();
    const bad = [];
    input.value.split("\n").forEach((raw, i) => {
      const line = raw.trim();
      if (!line || line.startsWith("#")) return;
      const parts = line.split(/\s+/);
      const ok = /^\d{4}-\d{2}-\d{2}$/.test(parts[0]) && parts.length >= 3 && /^[a-z0-9+-]+$/i.test(parts[1]);
      const sets = ok ? parts.slice(2).map(token) : [];
      if (!ok || sets.some((s) => !s)) { bad.push({ n: i + 1, text: line }); return; }
      const k = key(parts[1]);
      if (!lifts.has(k)) lifts.set(k, { name: parts[1], days: [] });
      const bw = sets.every((s) => s.bw);
      const best = sets.reduce((a, s) => {
        const v = bw ? s.load : e1rm(s) ?? 0;
        return v > a.v ? { v, s } : a;
      }, { v: -1, s: null });
      lifts.get(k).days.push({ day: parts[0], value: best.v, bw, set: best.s });
    });

    let html = "";
    if (bad.length) {
      html += `<div class="held"><b>Saving held:</b> ${bad.length} ${bad.length === 1 ? "line" : "lines"} the app can't read and would lose, so nothing is written until ${bad.length === 1 ? "it's" : "they're"} fixed. ${bad.slice(0, 2).map((b) => `Line ${b.n}: <code>${esc(b.text)}</code>`).join(" ")}</div>`;
    }
    for (const lift of lifts.values()) {
      const days = lift.days.sort((a, b) => a.day.localeCompare(b.day));
      const first = days[0], last = days[days.length - 1];
      const delta = last.value - first.value;
      const recent = days.slice(-3);
      const flat = days.length >= 3 && recent.every((d) => Math.abs(d.value - recent[0].value) < 0.01);
      const state = days.length < 2 ? "" : flat ? "flat" : delta > 0 ? "up" : "";
      const unit = last.bw ? "kg added" : "kg est. 1RM";
      const verdict = days.length < 2 ? `${days.length} day`
        : flat ? `flat for ${recent.length} sessions`
        : `${delta >= 0 ? "+" : "−"}${fmt(Math.abs(delta))} kg over ${days.length} sessions`;
      // Sparkline of the daily best.
      let spark = "";
      if (days.length > 1) {
        const vs = days.map((d) => d.value), lo = Math.min(...vs), hi = Math.max(...vs), span = hi - lo || 1;
        const pts = vs.map((v, i) => `${(i / (vs.length - 1)) * 300},${30 - ((v - lo) / span) * 26}`).join(" ");
        const colour = state === "up" ? "var(--progress)" : state === "flat" ? "var(--stall)" : "var(--accent)";
        spark = `<svg viewBox="-4 -2 308 36" preserveAspectRatio="none" aria-hidden="true"><polyline points="${pts}" fill="none" stroke="${colour}" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" vector-effect="non-scaling-stroke"/></svg>`;
      }
      html += `<div class="lift ${state}"><span class="name">${esc(lift.name.replace(/-/g, " "))}</span><span class="meta">${esc(verdict)}</span><span class="e1rm"><b>${fmt(last.value)}</b><small>${unit}</small></span>${spark}</div>`;
    }
    out.innerHTML = html || `<div class="held">No lines yet. Try <code>2026-11-30 squat 100x5 100x5</code>.</div>`;
  };

  input.addEventListener("input", render);
  render();
})();
