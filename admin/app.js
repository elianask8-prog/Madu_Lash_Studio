"use strict";

(() => {
  const $ = (s, root = document) => root.querySelector(s);
  const $$ = (s, root = document) => [...root.querySelectorAll(s)];
  const config = window.AGENDA_CONFIG || {};
  const zone = "America/Sao_Paulo";
  const state = { session: null, authEpoch: 0, date: today(), view: "month", page: "agenda", clients: [], procedures: [], entries: [], financeEntries: [], financePeriod: "month", selectedClient: null };
  let refreshInFlight = null;
  const loginScreen = $("#login-screen"), app = $("#app"), loginForm = $("#login-form"), loginMessage = $("#login-message");

  function today() { return new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date()); }
  function escText(value) { return String(value ?? ""); }
  function localDate(iso) { return new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date(iso)); }
  function localTime(iso) { return new Intl.DateTimeFormat("pt-BR", { timeZone: zone, hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).format(new Date(iso)); }
  function localISO(date, time = "00:00") {
    const [y, m, d] = date.split("-").map(Number), [h, minute] = time.split(":").map(Number);
    let instant = Date.UTC(y, m - 1, d, h, minute);
    const parts = new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).formatToParts(new Date(instant));
    const part = Object.fromEntries(parts.map(p => [p.type, p.value]));
    const represented = Date.UTC(+part.year, +part.month - 1, +part.day, +part.hour, +part.minute);
    instant += Date.UTC(y, m - 1, d, h, minute) - represented;
    return new Date(instant).toISOString();
  }
  function addDays(date, count) { const d = new Date(`${date}T12:00:00`); d.setDate(d.getDate() + count); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`; }
  function startOfWeek(date) { const d = new Date(`${date}T12:00:00`); return addDays(date, -((d.getDay() + 6) % 7)); }
  function fmtCurrency(cents) { return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format((Number(cents) || 0) / 100); }
  function centsFromInput(value) { if (String(value).trim() === "") throw new Error("Informe o valor em reais."); const n = Number(value); if (!Number.isFinite(n) || n < 0 || n > 1000000) throw new Error("Confira o valor informado."); return Math.round(n * 100); }
  function parseJson(text) { try { return JSON.parse(text); } catch { return null; } }
  function showMessage(target, text, error = false) { target.textContent = text; target.classList.toggle("is-error", error); }
  function setSession(session) { sessionStorage.setItem("madu_admin_session", JSON.stringify(session)); state.session = session; }
  function savedSession() { try { return parseJson(sessionStorage.getItem("madu_admin_session") || "null"); } catch { return null; } }
  function clearSession() { state.session = null; try { sessionStorage.removeItem("madu_admin_session"); } catch {} }
  function baseUrl() {
    let url;
    try { url = new URL(config.supabaseUrl); } catch { throw new Error("Configure o projeto Supabase antes de entrar."); }
    if (url.protocol !== "https:" || !url.hostname.endsWith(".supabase.co") || !config.anonKey) throw new Error("Configuração HTTPS do Supabase inválida.");
    return url.origin;
  }
  async function authRequest(path, body) {
    const response = await fetch(`${baseUrl()}/auth/v1/${path}`, { method: "POST", headers: { "Content-Type": "application/json", apikey: config.anonKey }, body: JSON.stringify(body), cache: "no-store", credentials: "omit" });
    const data = parseJson(await response.text());
    if (!response.ok) throw new Error("Falha de autenticação. Confira a conta e a conexão.");
    return data;
  }
  async function validAdmin(token) {
    const response = await fetch(`${baseUrl()}/rest/v1/rpc/is_agenda_admin`, { method: "POST", headers: { apikey: config.anonKey, Authorization: `Bearer ${token}`, "Content-Type": "application/json" }, body: "{}", cache: "no-store", credentials: "omit" });
    if (!response.ok) return false;
    return (await response.text()) === "true";
  }
  async function refreshSession() {
    if (!state.session) throw new Error("Sessão encerrada.");
    if (Number(state.session.expires_at) > Date.now() + 60000) return state.session.access_token;
    if (refreshInFlight) return refreshInFlight;
    const epoch = state.authEpoch;
    const refreshToken = state.session.refresh_token;
    const task = (async () => {
      try {
        const data = await authRequest("token?grant_type=refresh_token", { refresh_token: refreshToken });
        if (epoch !== state.authEpoch || !state.session) throw new Error("Sessão encerrada.");
        if (!data.access_token || !data.refresh_token) throw new Error("refresh");
        const renewed = { access_token: data.access_token, refresh_token: data.refresh_token, expires_at: Date.now() + Number(data.expires_in || 0) * 1000, user_id: state.session.user_id };
        sessionStorage.setItem("madu_admin_session", JSON.stringify(renewed));
        state.session = renewed;
        return state.session.access_token;
      } catch {
        if (epoch === state.authEpoch) { logout(); throw new Error("Sua sessão expirou. Entre novamente."); }
        throw new Error("Sessão encerrada.");
      }
    })();
    refreshInFlight = task;
    try { return await task; }
    finally { if (refreshInFlight === task) refreshInFlight = null; }
  }
  async function api(path, { method = "GET", body, prefer } = {}) {
    const epoch = state.authEpoch;
    const token = await refreshSession();
    const headers = { apikey: config.anonKey, Authorization: `Bearer ${token}`, Accept: "application/json" };
    if (body !== undefined) headers["Content-Type"] = "application/json";
    if (prefer) headers.Prefer = prefer;
    const response = await fetch(`${baseUrl()}/rest/v1/${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body), cache: "no-store", credentials: "omit" });
    if (epoch !== state.authEpoch || !state.session) throw new Error("Sessão encerrada.");
    if (response.status === 401) { logout(); throw new Error("Sua sessão expirou. Entre novamente."); }
    const text = await response.text();
    if (epoch !== state.authEpoch || !state.session) throw new Error("Sessão encerrada.");
    if (!response.ok) {
      const error = parseJson(text);
      if (error?.code === "23P01") throw new Error("Este horário conflita com outro atendimento ou bloqueio.");
      if (error?.code === "23505" || error?.code === "23503" || error?.code === "23514") throw new Error("Os dados não passaram pela validação. Confira os campos.");
      throw new Error("Não foi possível concluir a operação. Tente novamente.");
    }
    return text ? parseJson(text) : null;
  }
  function logout() {
    const token = state.session?.access_token;
    state.authEpoch++;
    refreshInFlight = null;
    clearSession(); app.hidden = true; loginScreen.hidden = false; loginForm.reset(); showMessage(loginMessage, "Sessão encerrada.");
    state.clients = []; state.procedures = []; state.entries = []; state.financeEntries = []; state.selectedClient = null;
    for (const selector of ["#calendar", "#clients-list", "#client-history", "#procedures-list", "#finance-summary", "#finance-list"]) $(selector).replaceChildren();
    $("#client-history").hidden = true;
    for (const dialog of $$('dialog[open]')) dialog.close();
    for (const form of $$(".dialog form")) form.reset();
    if (token && config.supabaseUrl && config.anonKey) {
      try { void fetch(`${baseUrl()}/auth/v1/logout?scope=local`, { method: "POST", headers: { apikey: config.anonKey, Authorization: `Bearer ${token}` }, cache: "no-store", credentials: "omit" }).catch(() => {}); } catch {}
    }
  }
  function toggleApp(yes) { loginScreen.hidden = yes; app.hidden = !yes; }
  function showErr(form, message) { $(".form-error", form).textContent = message; }
  function clearErr(form) { $(".form-error", form).textContent = ""; }

  loginForm.addEventListener("submit", async e => {
    e.preventDefault(); showMessage(loginMessage, ""); const button = $("button[type=submit]", loginForm); button.disabled = true;
    try {
      const data = await authRequest("token?grant_type=password", { email: loginForm.elements.email.value.trim(), password: loginForm.elements.password.value });
      if (!data?.access_token || !data.user?.id || !(await validAdmin(data.access_token))) throw new Error("Esta conta não está autorizada para administrar a agenda.");
      setSession({ access_token: data.access_token, refresh_token: data.refresh_token, expires_at: Date.now() + Number(data.expires_in || 0) * 1000, user_id: data.user.id });
      loginForm.reset(); toggleApp(true); showMessage($("#app-message"), ""); await openPage("agenda");
    } catch (err) { showMessage(loginMessage, err.message || "Não foi possível entrar.", true); }
    finally { button.disabled = false; }
  });

  async function restoreSession() {
    try {
      const saved = savedSession();
      if (!saved?.access_token || !saved?.refresh_token) return;
      state.session = saved;
      const token = await refreshSession();
      if (!(await validAdmin(token))) throw new Error("not-admin");
      toggleApp(true); await openPage("agenda");
    } catch { clearSession(); toggleApp(false); }
  }

  function rangeForView() {
    if (state.view === "day") return [state.date, addDays(state.date, 1)];
    if (state.view === "week") { const start = startOfWeek(state.date); return [start, addDays(start, 7)]; }
    const [year, month] = state.date.split("-").map(Number), first = `${year}-${String(month).padStart(2, "0")}-01`;
    const start = startOfWeek(first); return [start, addDays(start, 42)];
  }
  async function loadEntries(start, end) {
    const query = new URLSearchParams({ select: "*", starts_at: `lt.${localISO(end)}`, ends_at: `gt.${localISO(start)}`, order: "starts_at.asc" });
    return (await api(`calendar_entries?${query}`)) || [];
  }
  async function loadReferenceData() {
    const [clients, procedures] = await Promise.all([
      api("clients?select=*&order=name.asc"), api("procedures?select=*&order=name.asc")
    ]);
    state.clients = clients || []; state.procedures = procedures || [];
  }
  async function openPage(page) {
    const epoch = state.authEpoch;
    state.page = page; $$(".page").forEach(x => x.hidden = x.id !== `page-${page}`);
    $$(".nav-item").forEach(x => x.classList.toggle("active", x.dataset.page === page));
    $("#page-title").textContent = ({ agenda: "Agenda", clientes: "Clientes", procedimentos: "Procedimentos", financeiro: "Financeiro", configuracoes: "Configurações" })[page];
    $("#quick-add").hidden = page !== "agenda";
    try {
      await loadReferenceData();
      if (epoch !== state.authEpoch || !state.session) return;
      if (page === "agenda") { const [a, b] = rangeForView(); state.entries = await loadEntries(a, b); renderCalendar(); }
      if (page === "clientes") renderClients();
      if (page === "procedimentos") renderProcedures();
      if (page === "financeiro") await loadFinance();
      showMessage($("#app-message"), "");
    } catch (err) { showMessage($("#app-message"), err.message || "Não foi possível carregar os dados.", true); }
  }
  $("#navigation").addEventListener("click", e => { const button = e.target.closest("[data-page]"); if (button) openPage(button.dataset.page); });
  $("#logout").addEventListener("click", logout); $("#settings-logout").addEventListener("click", logout);

  function clientById(id) { return state.clients.find(c => c.id === id); }
  function procedureById(id) { return state.procedures.find(p => p.id === id); }
  function entryLabel(entry) { const client = clientById(entry.client_id); return entry.kind === "block" ? entry.title : `${client?.name || "Cliente"} · ${entry.title || procedureById(entry.procedure_id)?.name || "Atendimento"}`; }
  function entryColor(entry) { return entry.kind === "block" ? "#C9A075" : (procedureById(entry.procedure_id)?.color || "#C07E83"); }
  const insertedColors = new Set();
  function applyColorClass(element, color, prefix = "event-color-") {
    const safeColor = /^#[\da-f]{6}$/i.test(color || "") ? color.toLowerCase() : "#C07E83";
    const token = `${prefix}${safeColor.slice(1)}`;
    if (!insertedColors.has(token)) {
      try {
        const sheet = [...document.styleSheets].find(s => s.href && s.href.endsWith("/styles.css"));
        if (!sheet) return;
        const selector = prefix === "time-color-" ? `.time-event>.${token}` : `.${token}`;
        const declarations = prefix === "procedure-color-" ? `background-color:${safeColor}` : `background-color:${safeColor}25;border-left:3px solid ${safeColor}`;
        sheet.insertRule(`${selector}{${declarations}}`, sheet.cssRules.length);
        sheet.insertRule(`.${token}::before{background-color:${safeColor};color:${safeColor}}`, sheet.cssRules.length);
        insertedColors.add(token);
      } catch { return; }
    }
    element.classList.add(token);
  }
  function renderCalendar() {
    const titleDate = new Date(`${state.date}T12:00:00`);
    $("#date-picker").value = state.date;
    $("#calendar-title").textContent = state.view === "day"
      ? new Intl.DateTimeFormat("pt-BR", { timeZone: zone, weekday: "long", day: "numeric", month: "long", year: "numeric" }).format(new Date(localISO(state.date)))
      : new Intl.DateTimeFormat("pt-BR", { timeZone: zone, month: "long", year: "numeric" }).format(titleDate);
    $$("[data-view]").forEach(b => b.classList.toggle("selected", b.dataset.view === state.view));
    const cal = $("#calendar"); cal.replaceChildren();
    if (state.view === "month") renderMonth(cal); else if (state.view === "week") renderWeek(cal); else renderDay(cal);
  }
  const weekdayNames = ["Seg", "Ter", "Qua", "Qui", "Sex", "Sáb", "Dom"];
  function eventForDate(date) {
    const dayStart = localISO(date), dayEnd = localISO(addDays(date, 1));
    return state.entries.filter(e => e.status !== "cancelled" && e.starts_at < dayEnd && e.ends_at > dayStart).map(e => ({
      ...e,
      display_start: e.starts_at < dayStart ? dayStart : e.starts_at,
      display_end: e.ends_at > dayEnd ? dayEnd : e.ends_at,
      covers_day: e.starts_at < dayStart && e.ends_at >= dayEnd
    }));
  }
  function makeEvent(entry) {
    const b = document.createElement("button"); b.type = "button"; b.className = `event-chip${entry.kind === "block" ? " block-chip" : ""}`;
    if (entry.kind !== "block") applyColorClass(b, entryColor(entry));
    const startAt = entry.display_start || entry.starts_at, endAt = entry.display_end || entry.ends_at;
    const timeLabel = entry.covers_day ? "Dia inteiro" : localTime(startAt);
    b.textContent = `${timeLabel} ${entryLabel(entry)}`; b.title = `${entry.covers_day ? "Dia inteiro" : `${localTime(startAt)}–${localTime(endAt)}`} ${entryLabel(entry)}`;
    b.addEventListener("click", e => { e.stopPropagation(); editEntry(state.entries.find(item => item.id === entry.id) || entry); }); return b;
  }
  function renderMonth(cal) {
    const grid = document.createElement("div"); grid.className = "month-grid";
    weekdayNames.forEach(name => { const h = document.createElement("div"); h.className = "weekday"; h.textContent = name; grid.append(h); });
    const [start] = rangeForView(); const currentMonth = state.date.slice(0, 7);
    for (let i = 0; i < 42; i++) {
      const date = addDays(start, i), cell = document.createElement("div"); cell.className = "day-cell"; cell.tabIndex = 0; cell.setAttribute("role", "group"); cell.setAttribute("aria-label", `${date}, ${eventForDate(date).length} horários`);
      if (!date.startsWith(currentMonth)) cell.classList.add("outside"); if (date === today()) cell.classList.add("today"); if (date === state.date) cell.classList.add("selected-day");
      const number = document.createElement("span"); number.className = "day-number"; number.textContent = String(Number(date.slice(-2))); cell.append(number);
      const events = eventForDate(date); events.slice(0, 3).forEach(e => cell.append(makeEvent(e)));
      if (events.length > 3) { const more = document.createElement("div"); more.className = "more-events"; more.textContent = `+${events.length - 3} horários`; cell.append(more); }
      const selectDay = () => { const wasOutsideMonth = !date.startsWith(currentMonth); state.date = date; if (wasOutsideMonth) refreshCalendar().then(() => openEntry(date)); else { renderCalendar(); openEntry(date); } };
      cell.addEventListener("click", e => { if (e.target === cell || e.target === number || e.target.classList.contains("more-events")) selectDay(); });
      cell.addEventListener("keydown", e => { if ((e.key === "Enter" || e.key === " ") && (e.target === cell || e.target === number)) { e.preventDefault(); selectDay(); } }); grid.append(cell);
    } cal.append(grid);
  }
  function renderWeek(cal) {
    const grid = document.createElement("div"); grid.className = "week-grid"; const [start] = rangeForView();
    for (let i = 0; i < 7; i++) {
      const date = addDays(start, i), col = document.createElement("div"); col.className = "week-column";
      const h = document.createElement("h3"); h.textContent = weekdayNames[i]; const strong = document.createElement("strong"); strong.textContent = date.slice(-2); h.append(strong); h.addEventListener("click", () => { state.date = date; state.view = "day"; refreshCalendar(); }); col.append(h);
      col.tabIndex = 0; col.setAttribute("role", "group"); eventForDate(date).forEach(e => col.append(makeEvent(e))); col.addEventListener("click", e => { if (e.target === col) openEntry(date); }); col.addEventListener("keydown", e => { if ((e.key === "Enter" || e.key === " ") && e.target === col) { e.preventDefault(); openEntry(date); } }); grid.append(col);
    } cal.append(grid);
  }
  function renderDay(cal) {
    const wrap = document.createElement("div"); wrap.className = "day-view";
    const h = document.createElement("h3"); h.textContent = new Intl.DateTimeFormat("pt-BR", { timeZone: zone, dateStyle: "full" }).format(new Date(localISO(state.date))); wrap.append(h);
    const entries = eventForDate(state.date).sort((a,b) => a.starts_at.localeCompare(b.starts_at));
    if (!entries.length) { const empty = document.createElement("p"); empty.className = "muted"; empty.textContent = "Dia livre. Selecione o botão para adicionar um atendimento ou bloqueio."; wrap.append(empty); }
    entries.forEach(entry => { const row = document.createElement("div"); row.className = `time-event${entry.kind === "block" ? " block-event" : ""}`; row.tabIndex = 0; const time = document.createElement("time"); time.textContent = entry.covers_day ? "Dia inteiro" : `${localTime(entry.display_start)}–${localTime(entry.display_end)}`; const details = document.createElement("div"); if(entry.kind !== "block") applyColorClass(details, entryColor(entry), "time-color-"); const name = document.createElement("strong"); name.textContent = entryLabel(entry); const status = document.createElement("span"); status.textContent = entry.kind === "block" ? " · Bloqueio" : ` · ${{scheduled:"Agendado",confirmed:"Confirmado",completed:"Realizado",no_show:"Não compareceu"}[entry.status] || entry.status}`; details.append(name, status); row.append(time, details); const open = () => editEntry(state.entries.find(item => item.id === entry.id) || entry); row.addEventListener("click", open); row.addEventListener("keydown", e => {if(e.key === "Enter" || e.key === " "){e.preventDefault();open();}}); wrap.append(row); });
    const add = document.createElement("button"); add.className = "secondary"; add.textContent = "＋ Adicionar neste dia"; add.addEventListener("click", () => openEntry(state.date)); wrap.append(add); cal.append(wrap);
  }
  async function refreshCalendar() { try { const [a,b] = rangeForView(); state.entries = await loadEntries(a,b); renderCalendar(); showMessage($("#app-message"), ""); } catch (err) { showMessage($("#app-message"), err.message, true); } }
  $("#previous").addEventListener("click", () => { const d = new Date(`${state.date}T12:00:00`); if (state.view === "month") { d.setDate(1); d.setMonth(d.getMonth() - 1); } else d.setDate(d.getDate() - (state.view === "week" ? 7 : 1)); state.date = `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,"0")}-${String(d.getDate()).padStart(2,"0")}`; refreshCalendar(); });
  $("#next").addEventListener("click", () => { const d = new Date(`${state.date}T12:00:00`); if (state.view === "month") { d.setDate(1); d.setMonth(d.getMonth() + 1); } else d.setDate(d.getDate() + (state.view === "week" ? 7 : 1)); state.date = `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,"0")}-${String(d.getDate()).padStart(2,"0")}`; refreshCalendar(); });
  $("#today").addEventListener("click", () => { state.date = today(); refreshCalendar(); });
  $("#date-picker").addEventListener("change", e => { if (e.target.value) { state.date = e.target.value; refreshCalendar(); } });
  $$("[data-view]").forEach(b => b.addEventListener("click", () => { state.view = b.dataset.view; refreshCalendar(); }));

  const entryDialog = $("#entry-dialog"), entryForm = $("#entry-form");
  function fillChoices() {
    const client = $("#entry-client"), procedure = $("#entry-procedure"); client.replaceChildren();
    const create = document.createElement("option"); create.value = "new"; create.textContent = "＋ Cadastrar novo cliente"; client.append(create);
    state.clients.forEach(c => { const o = document.createElement("option"); o.value = c.id; o.textContent = `${c.name}${c.active ? "" : " (inativo)"}`; client.append(o); });
    procedure.replaceChildren(); const none = document.createElement("option"); none.value = ""; none.textContent = "Selecione um procedimento"; procedure.append(none);
    state.procedures.filter(p => p.active).forEach(p => { const o = document.createElement("option"); o.value = p.id; o.textContent = `${p.name} · ${fmtCurrency(p.price_cents)}`; procedure.append(o); });
  }
  function setEntryKind(kind) { entryForm.elements.entry_kind.value = kind; entryForm.elements.duration.max = kind === "block" ? "129600" : "720"; $$(".appointment-only", entryForm).forEach(x => x.hidden = kind !== "appointment"); $$(".new-client-fields", entryForm).forEach(x => x.hidden = kind !== "appointment" || $("#entry-client").value !== "new"); $$(".block-only", entryForm).forEach(x => x.hidden = kind !== "block"); }
  function updateEnd() { const [h,m] = (entryForm.elements.start.value || "00:00").split(":").map(Number); const duration = Number(entryForm.elements.duration.value) || 0; const total = h * 60 + m + duration; const endDate = addDays(entryForm.elements.date.value || state.date, Math.floor(total / 1440)); const endTime = `${String(Math.floor(total/60)%24).padStart(2,"0")}:${String(total%60).padStart(2,"0")}`; entryForm.elements.end_display.value = total >= 1440 ? `${endDate} ${endTime}` : endTime; }
  function openEntry(date = state.date) {
    entryForm.reset(); entryForm.elements.id.value = ""; entryForm.elements.date.value = date; entryForm.elements.start.value = "09:00"; entryForm.elements.duration.value = "60"; entryForm.elements.amount.value = "0";
    $("#entry-heading").textContent = "Novo atendimento"; $("#delete-entry").hidden = true; $("#mark-cancelled").hidden = true; fillChoices(); setEntryKind("appointment"); updateEnd(); clearErr(entryForm); entryDialog.showModal();
  }
  function editEntry(entry) {
    entryForm.reset(); fillChoices(); entryForm.elements.id.value = entry.id; entryForm.elements.entry_kind.value = entry.kind;
    entryForm.elements.date.value = localDate(entry.starts_at); entryForm.elements.start.value = localTime(entry.starts_at); entryForm.elements.duration.value = Math.max(5, Math.round((new Date(entry.ends_at) - new Date(entry.starts_at)) / 60000));
    entryForm.elements.status.value = entry.status; entryForm.elements.notes.value = entry.notes || ""; entryForm.elements.client_id.value = entry.client_id || "new";
    entryForm.elements.procedure_id.value = entry.procedure_id || ""; entryForm.elements.amount.value = ((entry.amount_cents || 0)/100).toFixed(2); entryForm.elements.paid.value = String(Boolean(entry.paid)); entryForm.elements.block_title.value = entry.title;
    const c = clientById(entry.client_id); if (c) { entryForm.elements.client_name.value = c.name; entryForm.elements.client_phone.value = c.phone || ""; }
    $("#entry-heading").textContent = entry.kind === "block" ? "Editar bloqueio" : "Editar atendimento"; $("#delete-entry").hidden = false; $("#mark-cancelled").hidden = entry.kind !== "appointment" || entry.status === "cancelled"; setEntryKind(entry.kind); updateEnd(); clearErr(entryForm); entryDialog.showModal();
  }
  $("#quick-add").addEventListener("click", () => openEntry());
  $("#entry-client").addEventListener("change", () => setEntryKind(entryForm.elements.entry_kind.value));
  entryForm.elements.entry_kind.addEventListener("change", e => { setEntryKind(e.target.value); $("#entry-heading").textContent = e.target.value === "block" ? "Novo bloqueio" : "Novo atendimento"; });
  $("#entry-procedure").addEventListener("change", e => { const p = procedureById(e.target.value); if (p) { entryForm.elements.duration.value = p.duration_minutes; entryForm.elements.amount.value = (p.price_cents/100).toFixed(2); updateEnd(); } });
  entryForm.elements.start.addEventListener("input", updateEnd); entryForm.elements.duration.addEventListener("input", updateEnd);
  entryForm.elements.date.addEventListener("change", updateEnd);
  entryForm.addEventListener("submit", async e => {
    e.preventDefault(); clearErr(entryForm); const submit = $("button[type=submit]", entryForm); submit.disabled = true;
    try {
      const f = entryForm.elements, kind = f.entry_kind.value, date = f.date.value, start = f.start.value, duration = Number(f.duration.value);
      const maxDuration = kind === "block" ? 129600 : 720;
      if (!date || !/^\d{2}:\d{2}$/.test(start) || !Number.isInteger(duration) || duration < 5 || duration > maxDuration) throw new Error("Confira data, horário e duração.");
      const startAt = localISO(date, start), endAt = new Date(new Date(startAt).getTime() + duration * 60000).toISOString();
      let clientId = null, title, procedureId = null, amount = null, status = "scheduled", notes = null, paid = false;
      if (kind === "appointment") {
        if (f.client_id.value === "new") {
          const name = f.client_name.value.trim(); if (!name) throw new Error("Informe o nome da cliente.");
          const created = await api("clients", { method: "POST", body: { name, phone: f.client_phone.value.trim() || null, active: true, notes: null }, prefer: "return=representation" }); clientId = created?.[0]?.id;
        } else clientId = f.client_id.value;
        if (!clientId) throw new Error("Selecione uma cliente.");
        procedureId = f.procedure_id.value || null; title = procedureById(procedureId)?.name || "Atendimento"; amount = centsFromInput(f.amount.value);
        status = f.status.value; notes = f.notes.value.trim() || null; paid = f.paid.value === "true";
      } else { title = f.block_title.value.trim(); if (!title) throw new Error("Informe o motivo do bloqueio."); }
      const payload = { kind, client_id: clientId, procedure_id: procedureId, title, starts_at: startAt, ends_at: endAt, status, notes, amount_cents: amount, paid };
      const id = f.id.value;
      if (id) await api(`calendar_entries?id=eq.${encodeURIComponent(id)}`, { method: "PATCH", body: payload, prefer: "return=minimal" });
      else await api("calendar_entries", { method: "POST", body: payload, prefer: "return=minimal" });
      entryDialog.close(); if (state.page === "agenda") await refreshCalendar(); showMessage($("#app-message"), "Horário salvo.");
    } catch (err) { showErr(entryForm, err.message || "Não foi possível salvar o horário."); }
    finally { submit.disabled = false; }
  });
  $("#delete-entry").addEventListener("click", async () => {
    const id = entryForm.elements.id.value; if (!id) return;
    if (!confirm("Excluir este horário permanentemente? Esta ação não pode ser desfeita.")) return;
    try { await api(`calendar_entries?id=eq.${encodeURIComponent(id)}`, { method: "DELETE", prefer: "return=minimal" }); entryDialog.close(); await refreshCalendar(); showMessage($("#app-message"), "Horário excluído."); }
    catch (err) { showErr(entryForm, err.message); }
  });
  $("#mark-cancelled").addEventListener("click", async () => {
    const id = entryForm.elements.id.value;
    if (!id || !confirm("Cancelar este atendimento? O horário ficará livre e o registro será preservado no histórico.")) return;
    try { await api(`calendar_entries?id=eq.${encodeURIComponent(id)}`, { method: "PATCH", body: { status: "cancelled" }, prefer: "return=minimal" }); entryDialog.close(); await refreshCalendar(); showMessage($("#app-message"), "Atendimento cancelado."); }
    catch (err) { showErr(entryForm, err.message); }
  });

  function textNode(parent, tag, value, className) { const n = document.createElement(tag); n.textContent = escText(value); if (className) n.className = className; parent.append(n); return n; }
  function renderClients() {
    const list = $("#clients-list"), term = $("#client-search").value.trim().toLocaleLowerCase("pt-BR"); list.replaceChildren();
    state.clients.filter(c => c.active && `${c.name} ${c.phone || ""}`.toLocaleLowerCase("pt-BR").includes(term)).forEach(c => {
      const card = document.createElement("article"); card.className = "record-card"; const info = document.createElement("div"); textNode(info,"h3",c.name); textNode(info,"p",c.phone || "Telefone não informado");
      const actions = document.createElement("div"); actions.className = "record-actions"; const history = document.createElement("button"); history.className = "secondary"; history.textContent = "Histórico"; history.addEventListener("click", () => showHistory(c)); const edit = document.createElement("button"); edit.className = "secondary"; edit.textContent = "Editar"; edit.addEventListener("click", () => editClient(c)); const archive = document.createElement("button"); archive.className = "danger-quiet"; archive.textContent = "Arquivar"; archive.addEventListener("click", () => archiveClient(c)); actions.append(history,edit,archive); card.append(info,actions); list.append(card);
    }); if (!list.children.length) textNode(list,"p","Nenhuma cliente encontrada.","muted");
  }
  $("#client-search").addEventListener("input", renderClients);
  const clientDialog = $("#client-dialog"), clientForm = $("#client-form");
  function editClient(c) { clientForm.reset(); clientForm.elements.id.value = c?.id || ""; clientForm.elements.name.value = c?.name || ""; clientForm.elements.phone.value = c?.phone || ""; clientForm.elements.notes.value = c?.notes || ""; $("#client-heading").textContent = c ? "Editar cliente" : "Novo cliente"; clearErr(clientForm); clientDialog.showModal(); }
  $("#new-client").addEventListener("click", () => editClient());
  clientForm.addEventListener("submit", async e => { e.preventDefault(); clearErr(clientForm); const f=clientForm.elements, body={ name:f.name.value.trim(), phone:f.phone.value.trim()||null, notes:f.notes.value.trim()||null, active:true }; try { if (!body.name) throw new Error("Informe o nome."); if(f.id.value) await api(`clients?id=eq.${encodeURIComponent(f.id.value)}`,{method:"PATCH",body,prefer:"return=minimal"}); else await api("clients",{method:"POST",body,prefer:"return=minimal"}); clientDialog.close(); await loadReferenceData(); renderClients(); } catch(err) { showErr(clientForm,err.message); } });
  async function archiveClient(c) { if (!confirm(`Arquivar ${c.name}? O histórico de atendimentos será preservado.`)) return; try { await api(`clients?id=eq.${encodeURIComponent(c.id)}`,{method:"PATCH",body:{active:false},prefer:"return=minimal"}); await loadReferenceData(); renderClients(); $("#client-history").hidden=true; } catch(err) { showMessage($("#app-message"),err.message,true); } }
  async function showHistory(c) {
    try {
      const query=new URLSearchParams({select:"*",client_id:`eq.${c.id}`,order:"starts_at.desc"}); const items=await api(`calendar_entries?${query}`)||[]; const box=$("#client-history"); box.replaceChildren(); box.hidden=false; textNode(box,"h2",`Histórico · ${c.name}`,"subheading");
      if(!items.length) { textNode(box,"p","Sem atendimentos registrados.","muted"); return; }
      const table=document.createElement("table"), head=document.createElement("thead"), hr=document.createElement("tr"); ["Data","Procedimento","Status","Valor"].forEach(x=>textNode(hr,"th",x)); head.append(hr); table.append(head); const body=document.createElement("tbody");
      items.forEach(item=>{const row=document.createElement("tr"); textNode(row,"td",`${localDate(item.starts_at)} ${localTime(item.starts_at)}`); textNode(row,"td",item.title); textNode(row,"td",({scheduled:"Agendado",confirmed:"Confirmado",completed:"Realizado",cancelled:"Cancelado",no_show:"Não compareceu"})[item.status]); textNode(row,"td",fmtCurrency(item.amount_cents)); body.append(row);}); table.append(body); box.append(table);
    } catch(err) { showMessage($("#app-message"),err.message,true); }
  }

  function renderProcedures() {
    const list=$("#procedures-list"); list.replaceChildren(); state.procedures.forEach(p=>{const card=document.createElement("article");card.className="record-card";const info=document.createElement("div");const title=textNode(info,"h3",p.name);const swatch=document.createElement("span");swatch.className="color-swatch";applyColorClass(swatch,p.color,"procedure-color-");title.prepend(swatch);textNode(info,"p",`${fmtCurrency(p.price_cents)} · ${p.duration_minutes} min${p.active?"":" · Arquivado"}`);const actions=document.createElement("div");actions.className="record-actions";const edit=document.createElement("button");edit.className="secondary";edit.textContent="Editar";edit.addEventListener("click",()=>editProcedure(p));actions.append(edit);if(p.active){const archive=document.createElement("button");archive.className="danger-quiet";archive.textContent="Arquivar";archive.addEventListener("click",()=>archiveProcedure(p));actions.append(archive);}card.append(info,actions);list.append(card);});if(!list.children.length)textNode(list,"p","Nenhum procedimento cadastrado.","muted");
  }
  const procedureDialog=$("#procedure-dialog"), procedureForm=$("#procedure-form");
  function editProcedure(p){procedureForm.reset();procedureForm.dataset.active=p?String(Boolean(p.active)):"true";procedureForm.elements.id.value=p?.id||"";procedureForm.elements.name.value=p?.name||"";procedureForm.elements.price.value=p?(p.price_cents/100).toFixed(2):"";procedureForm.elements.duration.value=p?.duration_minutes||60;procedureForm.elements.color.value=p?.color||"#C07E83";$("#procedure-heading").textContent=p?"Editar procedimento":"Novo procedimento";clearErr(procedureForm);procedureDialog.showModal();}
  $("#new-procedure").addEventListener("click",()=>editProcedure());
  procedureForm.addEventListener("submit",async e=>{e.preventDefault();clearErr(procedureForm);const f=procedureForm.elements,duration=Number(f.duration.value);try{if(!Number.isInteger(duration)||duration<5||duration>720)throw new Error("Duração deve ser de 5 a 720 minutos.");const body={name:f.name.value.trim(),price_cents:centsFromInput(f.price.value),duration_minutes:duration,color:f.color.value,active:procedureForm.dataset.active!=="false"};if(!body.name)throw new Error("Informe o nome do procedimento.");if(f.id.value)await api(`procedures?id=eq.${encodeURIComponent(f.id.value)}`,{method:"PATCH",body,prefer:"return=minimal"});else await api("procedures",{method:"POST",body,prefer:"return=minimal"});procedureDialog.close();await loadReferenceData();renderProcedures();}catch(err){showErr(procedureForm,err.message);}});
  async function archiveProcedure(p){if(!confirm(`Arquivar ${p.name}? Os atendimentos existentes serão preservados.`))return;try{await api(`procedures?id=eq.${encodeURIComponent(p.id)}`,{method:"PATCH",body:{active:false},prefer:"return=minimal"});await loadReferenceData();renderProcedures();}catch(err){showMessage($("#app-message"),err.message,true);}}

  function financeRange() { const d= $("#finance-date").value || state.date; if(state.financePeriod==="day")return[d,addDays(d,1)];if(state.financePeriod==="week"){const s=startOfWeek(d);return[s,addDays(s,7)];}const y=+d.slice(0,4),m=+d.slice(5,7),s=`${y}-${String(m).padStart(2,"0")}-01`,end=new Date(y,m,1);return[s,`${end.getFullYear()}-${String(end.getMonth()+1).padStart(2,"0")}-01`]; }
  async function loadFinance(){if(!$("#finance-date").value)$("#finance-date").value=state.date;const [a,b]=financeRange();state.financeEntries=await loadEntries(a,b);renderFinance();}
  function renderFinance(){const [periodStart,periodEnd]=financeRange();const valid=state.financeEntries.filter(e=>e.kind==="appointment"&&e.status!=="cancelled"&&localDate(e.starts_at)>=periodStart&&localDate(e.starts_at)<periodEnd),done=valid.filter(e=>e.status==="completed"),received=valid.filter(e=>e.paid).reduce((n,e)=>n+(e.amount_cents||0),0),pending=valid.filter(e=>!e.paid).reduce((n,e)=>n+(e.amount_cents||0),0),billed=done.reduce((n,e)=>n+(e.amount_cents||0),0);const metrics=$("#finance-summary");metrics.replaceChildren();[["Atendimentos realizados",String(done.length)],["Valores recebidos",fmtCurrency(received)],["Valores pendentes",fmtCurrency(pending)],["Faturamento realizado",fmtCurrency(billed)]].forEach(([label,value])=>{const card=document.createElement("div");card.className="metric";textNode(card,"span",label);textNode(card,"strong",value);metrics.append(card);});const list=$("#finance-list");list.replaceChildren();valid.sort((a,b)=>a.starts_at.localeCompare(b.starts_at)).forEach(entry=>{const card=document.createElement("article");card.className="record-card";const info=document.createElement("div");textNode(info,"h3",entryLabel(entry));textNode(info,"p",`${localDate(entry.starts_at)} · ${localTime(entry.starts_at)} · ${{scheduled:"Agendado",confirmed:"Confirmado",completed:"Realizado",no_show:"Não compareceu"}[entry.status]||entry.status}`);const value=document.createElement("strong");value.textContent=`${fmtCurrency(entry.amount_cents)} · ${entry.paid?"Recebido":"Pendente"}`;card.append(info,value);list.append(card);});if(!valid.length)textNode(list,"p","Nenhum atendimento neste período.","muted");}
  $("#finance-date").addEventListener("change",loadFinance);$$("[data-period]").forEach(b=>b.addEventListener("click",()=>{$$("[data-period]").forEach(x=>x.classList.toggle("selected",x===b));state.financePeriod=b.dataset.period;loadFinance().catch(err=>showMessage($("#app-message"),err.message,true));}));

  $$(".close-dialog").forEach(b=>b.addEventListener("click",()=>b.closest("dialog").close()));
  $("#quick-add").hidden=true;
  const initialDate=$("#finance-date"); initialDate.value=state.date;
  restoreSession();
  if ("serviceWorker" in navigator) window.addEventListener("load", () => { navigator.serviceWorker.register("./sw.js", { scope: "./" }).catch(() => {}); });
})();
