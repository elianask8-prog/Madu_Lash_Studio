"use strict";

(() => {
  const $ = (s, root = document) => root.querySelector(s);
  const $$ = (s, root = document) => [...root.querySelectorAll(s)];
  const config = window.AGENDA_CONFIG || {};
  const zone = "America/Sao_Paulo";
  const state = { session: null, authEpoch: 0, date: today(), view: "month", page: "agenda", clients: [], procedures: [], entries: [], financeEntries: [], financePayments: [], financeReceivedCents: 0, financeLegacyCents: 0, financePeriod: "month", selectedClient: null, templates: [], settings: { closing_time: "20:00", establishment_name: "Madu Lash Studio" }, closeDate: null, closeEntries: [] };
  let refreshInFlight = null;
  let pendingCloseCheck = false;
  const loginScreen = $("#login-screen"), app = $("#app"), loginForm = $("#login-form"), loginMessage = $("#login-message");

  function dateKey(value) { const parts = new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(value); const p = Object.fromEntries(parts.map(x => [x.type, x.value])); return `${p.year}-${p.month}-${p.day}`; }
  function today() { return dateKey(new Date()); }
  function escText(value) { return String(value ?? ""); }
  function localDate(iso) { return dateKey(new Date(iso)); }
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
  function addDays(date, count) { const d = new Date(`${date}T12:00:00Z`); d.setUTCDate(d.getUTCDate() + count); return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}-${String(d.getUTCDate()).padStart(2, "0")}`; }
  function startOfWeek(date) { const d = new Date(`${date}T12:00:00Z`); return addDays(date, -((d.getUTCDay() + 6) % 7)); }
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
      if (error?.code === "40001") throw new Error("Este registro foi alterado. Recarregue os dados antes de tentar novamente.");
      if (error?.code === "23P01") throw new Error("Este horário conflita com outro atendimento ou bloqueio.");
      if (error?.code === "23505" || error?.code === "23503" || error?.code === "23514") throw new Error("Os dados não passaram pela validação. Confira os campos.");
      const resource = path.split("?")[0];
      const code = /^(?:PGRST\d{3}|[0-9A-Z]{5})$/.test(error?.code || "") ? error.code : response.status;
      const detail = `(${resource}, ${code})`;
      if (["PGRST205", "PGRST202", "PGRST204", "42P01", "42703", "42883"].includes(code))
        throw new Error(`Recurso indisponível ${detail}. Confira as migrações do Bloco 05 e o esquema da API.`);
      if (response.status === 403 || code === "42501") throw new Error(`Acesso negado ${detail}. Confira as permissões da conta.`);
      throw new Error(`Falha na operação ${detail}. Tente novamente.`);
    }
    return text ? parseJson(text) : null;
  }
  function logout() {
    v11Booking = null;
    const token = state.session?.access_token;
    state.authEpoch++;
    refreshInFlight = null;
    clearSession(); app.hidden = true; loginScreen.hidden = false; loginForm.reset(); showMessage(loginMessage, "Sessão encerrada.");
    state.clients = []; state.procedures = []; state.entries = []; state.financeEntries = []; state.financePayments = []; state.financeReceivedCents = 0; state.financeLegacyCents = 0; state.templates = []; state.selectedClient = null;
    for (const selector of ["#calendar", "#clients-list", "#client-history", "#procedures-list", "#finance-summary", "#finance-list", "#templates-list", "#closing-content"]) $(selector).replaceChildren();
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
  async function loadClients() {
    state.clients = await api("clients?select=*&order=name.asc") || [];
  }
  async function loadProcedures() {
    state.procedures = await api("procedures?select=*&order=name.asc") || [];
  }
  async function openPage(page) {
    const epoch = state.authEpoch;
    state.page = page; $$(".page").forEach(x => x.hidden = x.id !== `page-${page}`);
    $$(".nav-item").forEach(x => x.classList.toggle("active", x.dataset.page === page));
    $("#page-title").textContent = ({ agenda: "Agenda", clientes: "Clientes", procedimentos: "Procedimentos", financeiro: "Financeiro", configuracoes: "Configurações" })[page];
    $("#quick-add").hidden = page !== "agenda";
    try {
      if (page === "clientes") await loadClients();
      if (page === "procedimentos") await loadProcedures();
      if (page === "agenda" || page === "financeiro") await Promise.all([loadClients(), loadProcedures()]);
      if (epoch !== state.authEpoch || !state.session || state.page !== page) return;
      if (page === "configuracoes") await loadSettings();
      if (page === "agenda") {
        const [a, b] = rangeForView();
        state.entries = await loadEntries(a, b);
        if (state.page !== page) return;
        renderCalendar();
        if (!state.templates.length) await loadSettings();
      }
      if (page === "clientes") renderClients();
      if (page === "procedimentos") renderProcedures();
      if (page === "financeiro") await loadFinance();
      if (state.page !== page) return;
      showMessage($("#app-message"), "");
      if (page === "agenda") await checkPendingClosing();
    } catch (err) { if (state.page === page) showMessage($("#app-message"), err.message || "Não foi possível carregar os dados.", true); }
  }
  $("#navigation").addEventListener("click", e => { const button = e.target.closest("[data-page]"); if (button) openPage(button.dataset.page); });
  $("#logout").addEventListener("click", logout); $("#settings-logout").addEventListener("click", logout);

  async function loadSettings() {
    const [settings, templates] = await Promise.all([
      api("agenda_settings?select=*&id=eq.true"), api("message_templates?select=*&order=is_default.desc,label.asc")
    ]);
    if (!settings?.[0]) throw new Error("Configurações indisponíveis. Confira o registro inicial e a política de acesso.");
    state.settings = settings[0]; state.templates = templates || [];
    $("#closing-time").value = state.settings.closing_time; $("#establishment-name").value = state.settings.establishment_name;
    renderTemplates();
  }
  function renderTemplates() {
    const list = $("#templates-list"); list.replaceChildren();
    state.templates.forEach(template => {
      const card = document.createElement("article"); card.className = "record-card"; const info = document.createElement("div");
      textNode(info,"h3",template.label); textNode(info,"p",template.is_default ? "Modelo inicial" : "Modelo personalizado");
      const edit = document.createElement("button"); edit.type="button"; edit.className="secondary"; edit.textContent="Editar"; edit.addEventListener("click",()=>editTemplate(template));
      card.append(info,edit); list.append(card);
    });
  }
  const settingsForm=$("#settings-form");
  settingsForm.addEventListener("submit",async e=>{e.preventDefault();clearErr(settingsForm);try{const f=settingsForm.elements;const body={closing_time:f.closing_time.value,establishment_name:f.establishment_name.value.trim(),updated_at:new Date().toISOString()};if(!body.closing_time||!body.establishment_name)throw new Error("Preencha o horário e o nome do estabelecimento.");const saved=await api("agenda_settings?id=eq.true",{method:"PATCH",body,prefer:"return=representation"});if(!saved?.[0])throw new Error("Nenhuma configuração atualizada. Confira as permissões.");state.settings=saved[0];showMessage($("#app-message"),"Configurações salvas.");await checkPendingClosing();}catch(err){showErr(settingsForm,err.message);}});

  const templateDialog=$("#template-dialog"), templateForm=$("#template-form");
  function editTemplate(template){templateForm.reset();templateForm.elements.id.value=template?.id||"";templateForm.elements.label.value=template?.label||"";templateForm.elements.body.value=template?.body||"";templateForm.dataset.default=String(Boolean(template?.is_default));$("#template-heading").textContent=template?"Editar modelo":"Novo modelo";$("#delete-template").hidden=!template||template.is_default;clearErr(templateForm);templateDialog.showModal();}
  $("#new-template").addEventListener("click",()=>editTemplate());
  templateForm.addEventListener("submit",async e=>{e.preventDefault();clearErr(templateForm);try{const f=templateForm.elements;const label=f.label.value.trim(),bodyText=f.body.value.trim();if(!label||!bodyText)throw new Error("Informe o nome e o texto do modelo.");const id=f.id.value||`custom_${crypto.randomUUID().replaceAll("-","").slice(0,24)}`;const body={id,label,body:bodyText,is_default:templateForm.dataset.default==="true",updated_at:new Date().toISOString()};if(f.id.value)await api(`message_templates?id=eq.${encodeURIComponent(id)}`,{method:"PATCH",body:{label,body:bodyText,updated_at:body.updated_at},prefer:"return=minimal"});else await api("message_templates",{method:"POST",body,prefer:"return=minimal"});templateDialog.close();await loadSettings();}catch(err){showErr(templateForm,err.message);}});
  $("#delete-template").addEventListener("click",async()=>{const id=templateForm.elements.id.value;if(!id||templateForm.dataset.default==="true")return;if(!confirm("Excluir este modelo personalizado?"))return;try{await api(`message_templates?id=eq.${encodeURIComponent(id)}`,{method:"DELETE",prefer:"return=minimal"});templateDialog.close();await loadSettings();}catch(err){showErr(templateForm,err.message);}});

  function normalizePhone(value){let digits=String(value||"").replace(/\D/g,"");if(digits.startsWith("00"))digits=digits.slice(2);if(digits.length===10||digits.length===11)digits=`55${digits}`;if(!/^55[1-9][0-9][2-9][0-9]{7,8}$/.test(digits))throw new Error("Telefone inválido. Confira o DDD e o número com WhatsApp.");return digits;}
  function templateValues(client,entry){return {nome:client?.name||"",data:entry?new Intl.DateTimeFormat("pt-BR",{timeZone:zone,dateStyle:"long"}).format(new Date(entry.starts_at)):"",horario:entry?localTime(entry.starts_at):"",procedimento:entry?.title||procedureById(entry?.procedure_id)?.name||"",valor:entry?fmtCurrency(entry.amount_cents):"",estabelecimento:state.settings.establishment_name||"Madu Lash Studio"};}
  function fillTemplate(body,values){return body.replace(/{{\s*(nome|data|horario|procedimento|valor|estabelecimento)\s*}}/gi,(_,key)=>values[key.toLowerCase()]||"");}
  const messageDialog=$("#message-dialog"),messageForm=$("#message-form");
  function composeMessage(client,entry=null){if(!client?.phone){showMessage($("#app-message"),"Cadastre um telefone para esta cliente.",true);return;}try{normalizePhone(client.phone);}catch(err){showMessage($("#app-message"),err.message,true);return;}const select=messageForm.elements.template_id;select.replaceChildren();state.templates.forEach(t=>{const o=document.createElement("option");o.value=t.id;o.textContent=t.label;select.append(o);});messageForm.reset();messageForm.elements.client_id.value=client.id;messageForm.elements.entry_id.value=entry?.id||"";select.value=state.templates[0]?.id||"";const selected=state.templates.find(t=>t.id===select.value);messageForm.elements.preview.value=selected?fillTemplate(selected.body,templateValues(client,entry)):"";clearErr(messageForm);messageDialog.showModal();}
  messageForm.elements.template_id.addEventListener("change",()=>{const t=state.templates.find(x=>x.id===messageForm.elements.template_id.value),c=clientById(messageForm.elements.client_id.value),entry=state.entries.find(x=>x.id===messageForm.elements.entry_id.value);if(t)messageForm.elements.preview.value=fillTemplate(t.body,templateValues(c,entry));});
  messageForm.addEventListener("submit",e=>{e.preventDefault();clearErr(messageForm);try{const phone=normalizePhone(clientById(messageForm.elements.client_id.value)?.phone);const text=messageForm.elements.preview.value.trim();if(!text)throw new Error("Escreva uma mensagem antes de abrir o WhatsApp.");const url=`https://wa.me/${phone}?text=${encodeURIComponent(text)}`;window.open(url,"_blank","noopener,noreferrer");messageDialog.close();}catch(err){showErr(messageForm,err.message);}});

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
    const titleDate = new Date(`${state.date}T12:00:00Z`);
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
    const filter = $("#status-filter").value;
    return state.entries.filter(e => (e.kind === "block" || (filter === "all" ? e.status !== "cancelled" : e.status === filter)) && e.starts_at < dayEnd && e.ends_at > dayStart).map(e => ({
      ...e,
      display_start: e.starts_at < dayStart ? dayStart : e.starts_at,
      display_end: e.ends_at > dayEnd ? dayEnd : e.ends_at,
      covers_day: e.starts_at < dayStart && e.ends_at >= dayEnd
    }));
  }
  function makeEvent(entry) {
    const b = document.createElement("button"); b.type = "button"; b.className = `event-chip${entry.kind === "block" ? " block-chip" : ` status-${entry.status}`}`;
    const startAt = entry.display_start || entry.starts_at, endAt = entry.display_end || entry.ends_at;
    const timeLabel = entry.covers_day ? "Dia inteiro" : localTime(startAt);
    b.textContent = `${timeLabel} ${entryLabel(entry)}`; b.title = `${entry.covers_day ? "Dia inteiro" : `${localTime(startAt)}–${localTime(endAt)}`} ${entryLabel(entry)}`;
    b.addEventListener("click", e => { e.stopPropagation(); editEntry(state.entries.find(item => item.id === entry.id) || entry); }); return b;
  }
  const statusLabels = { scheduled: "Aguardando confirmação", confirmed: "Confirmado", in_service: "Em atendimento", completed: "Finalizado", cancelled: "Cancelado", no_show: "Não atendido" };
  $("#status-filter").addEventListener("change", renderCalendar);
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
    entries.forEach(entry => { const row = document.createElement("div"); row.className = `time-event${entry.kind === "block" ? " block-event" : ` status-${entry.status}`}`; row.tabIndex = 0; const time = document.createElement("time"); time.textContent = entry.covers_day ? "Dia inteiro" : `${localTime(entry.display_start)}–${localTime(entry.display_end)}`; const details = document.createElement("div"); const name = document.createElement("strong"); name.textContent = entryLabel(entry); const status = document.createElement("span"); status.textContent = entry.kind === "block" ? " · Bloqueio" : ` · ${statusLabels[entry.status]||entry.status}`; details.append(name, status); row.append(time, details); const open = () => editEntry(state.entries.find(item => item.id === entry.id) || entry); row.addEventListener("click", open); row.addEventListener("keydown", e => {if(e.key === "Enter" || e.key === " "){e.preventDefault();open();}}); wrap.append(row); });
    const add = document.createElement("button"); add.className = "secondary"; add.textContent = "＋ Adicionar neste dia"; add.addEventListener("click", () => openEntry(state.date)); wrap.append(add); cal.append(wrap);
  }
  async function refreshCalendar() { try { const [a,b] = rangeForView(); state.entries = await loadEntries(a,b); renderCalendar(); showMessage($("#app-message"), ""); } catch (err) { showMessage($("#app-message"), err.message, true); } }
  $("#previous").addEventListener("click", () => { const d = new Date(`${state.date}T12:00:00Z`); if (state.view === "month") { d.setUTCDate(1); d.setUTCMonth(d.getUTCMonth() - 1); } else d.setUTCDate(d.getUTCDate() - (state.view === "week" ? 7 : 1)); state.date = `${d.getUTCFullYear()}-${String(d.getUTCMonth()+1).padStart(2,"0")}-${String(d.getUTCDate()).padStart(2,"0")}`; refreshCalendar(); });
  $("#next").addEventListener("click", () => { const d = new Date(`${state.date}T12:00:00Z`); if (state.view === "month") { d.setUTCDate(1); d.setUTCMonth(d.getUTCMonth() + 1); } else d.setUTCDate(d.getUTCDate() + (state.view === "week" ? 7 : 1)); state.date = `${d.getUTCFullYear()}-${String(d.getUTCMonth()+1).padStart(2,"0")}-${String(d.getUTCDate()).padStart(2,"0")}`; refreshCalendar(); });
  $("#today").addEventListener("click", () => { state.date = today(); refreshCalendar(); });
  $("#date-picker").addEventListener("change", e => { if (e.target.value) { state.date = e.target.value; refreshCalendar(); } });
  $$("[data-view]").forEach(b => b.addEventListener("click", () => { state.view = b.dataset.view; refreshCalendar(); }));

  const entryDialog = $("#entry-dialog"), entryForm = $("#entry-form");
  let v11EntryEpoch = 0;
  let v11EntryReady = false;
  let v11Booking = null;
  let v11Saving = false;
  let v11Drafts = [];
  let v11Correction = null;
  let v11CorrectionRequest = null;
  let v11EditedEntry = null;
  const batchPanel = document.createElement("section");
  batchPanel.className = "v11-panel";
  batchPanel.hidden = true;
  const batchList = document.createElement("div");
  const batchAdd = document.createElement("button");
  batchAdd.type = "button"; batchAdd.className = "secondary";
  batchAdd.textContent = "+ Guardar horário e adicionar outro";
  batchPanel.append(batchList, batchAdd);
  $(".form-error", entryForm).before(batchPanel);
  const correctionPanel = document.createElement("section");
  correctionPanel.className = "v11-panel"; correctionPanel.hidden = true;
  const reasonLabel = document.createElement("label");
  reasonLabel.textContent = "Justificativa da correção";
  const correctionReason = document.createElement("textarea");
  correctionReason.maxLength = 1000; reasonLabel.append(correctionReason);
  const discountLabel = document.createElement("label");
  discountLabel.textContent = "Desconto corrigido (R$)";
  const correctionDiscount = document.createElement("input");
  correctionDiscount.type = "number"; correctionDiscount.min = "0"; correctionDiscount.step = "0.01";
  discountLabel.append(correctionDiscount);
  const correctionInfo = document.createElement("p");
  correctionPanel.append(correctionInfo, reasonLabel, discountLabel);
  batchPanel.after(correctionPanel);
  function v11Draft() {
    const f = entryForm.elements;
    if (!f.date.value || !/^\d{2}:\d{2}$/.test(f.start.value)) throw new Error("Confira data e horário.");
    return {starts_at:localISO(f.date.value,f.start.value),selection:v11ProcedureSelection(),...v11ProcedureTotals(),notes:f.notes.value.trim()||null};
  }
  function v11RenderBatch() {
    batchList.replaceChildren();
    v11Drafts.forEach((draft,index) => {
      const row = document.createElement("p");
      row.textContent = `${localDate(draft.starts_at)} às ${localTime(draft.starts_at)} · ${draft.duration_minutes} min · ${fmtCurrency(draft.amount_cents)} `;
      const remove = document.createElement("button"); remove.type="button"; remove.className="danger-quiet"; remove.textContent="Remover";
      remove.addEventListener("click",()=>{if(v11Saving||v11Booking)return;v11Drafts.splice(index,1);v11RenderBatch();});
      row.append(remove); batchList.append(row);
    });
    batchAdd.disabled = v11Drafts.length >= 19 || Boolean(v11Booking);
    entryForm.elements.entry_kind.disabled = v11Drafts.length > 0 || Boolean(v11EditedEntry);
  }
  batchAdd.addEventListener("click",()=>{
    if(v11Saving||v11Booking||!v11EntryReady||v11EditedEntry||entryForm.elements.entry_kind.value!=="appointment"||v11Drafts.length>=19)return;
    try {
      v11Drafts.push(v11Draft());
      v11ResetProcedures(); entryForm.elements.notes.value="";
      v11RenderBatch(); clearErr(entryForm);
    } catch(err){showErr(entryForm,err.message);}
  });
  function v11ResetExtras() {
    v11Drafts=[]; v11Correction=null; v11CorrectionRequest=null; v11EditedEntry=null;
    correctionPanel.hidden=true; correctionReason.value=""; correctionDiscount.value=""; correctionInfo.textContent="";
    batchPanel.hidden=true; v11RenderBatch();
  }

  const v11Procedures = {
    rows: [],
    historical: [],
    readOnly: false
  };

  function v11ProcedureTotals() {
    let amount = 0;
    let duration = 0;

    for (const item of v11Procedures.rows) {
      if (!Number.isSafeInteger(item.price_cents) ||
          item.price_cents < 0 ||
          item.price_cents > 100000000) {
        throw new Error("Confira o valor do procedimento.");
      }

      if (!Number.isInteger(item.duration_minutes) ||
          item.duration_minutes < 5 ||
          item.duration_minutes > 720) {
        throw new Error("Confira a duracao do procedimento.");
      }

      amount += item.price_cents;
      duration += item.duration_minutes;
    }

    if (v11Procedures.rows.length > 20 ||
        amount > 100000000 ||
        duration > 720) {
      throw new Error("Limite de procedimentos, valor ou duracao excedido.");
    }

    return {
      amount_cents: amount,
      duration_minutes: duration
    };
  }

  function v11ProcedureSelection() {
    if (!v11Procedures.rows.length) {
      throw new Error("Adicione pelo menos um procedimento.");
    }

    v11ProcedureTotals();

    return v11Procedures.rows.map(item => ({
      ...(item.source === "historical"
        ? {
            source: "historical",
            position: item.position
          }
        : {
            source: "catalog",
            procedure_id: item.procedure_id
          }),
      price_cents: item.price_cents,
      duration_minutes: item.duration_minutes
    }));
  }

  function v11UpdateProcedureTotals() {
    const target = $("#procedure-items-total");

    try {
      const totals = v11ProcedureTotals();

      target.textContent =
        `${v11Procedures.rows.length} procedimento(s) | ` +
        `${totals.duration_minutes} min | ` +
        fmtCurrency(totals.amount_cents);

      if (entryForm.elements.entry_kind.value === "appointment") {
        entryForm.elements.amount.value =
          (totals.amount_cents / 100).toFixed(2);

        entryForm.elements.duration.value =
          String(totals.duration_minutes);

        updateEnd();
      }

      return totals;

    } catch (err) {
      target.textContent = err.message;
      return null;
    }
  }

  function v11AddProcedure(procedureId) {
    if (v11Procedures.readOnly) return;

    if (v11Procedures.rows.length >= 20) {
      throw new Error("Limite de 20 procedimentos por atendimento.");
    }

    const procedure = procedureById(procedureId);

    if (!procedure || !procedure.active) {
      throw new Error("Selecione um procedimento ativo.");
    }

    v11Procedures.rows.push({
      source: "catalog",
      procedure_id: procedure.id,
      procedure_name: procedure.name,
      price_cents: Number(procedure.price_cents),
      duration_minutes: Number(procedure.duration_minutes)
    });

    v11RenderProcedures();
  }

  function v11LoadHistoricalProcedures(items, readOnly = false) {
    if (!Array.isArray(items) || !items.length) {
      throw new Error("Procedimentos historicos indisponiveis.");
    }

    v11Procedures.historical = items.map(item => ({...item}));
    v11Procedures.readOnly = readOnly;

    v11Procedures.rows = items.map(item => ({
      source: "historical",
      position: Number(item.position),
      procedure_id: item.procedure_id,
      procedure_name: item.procedure_name,
      price_cents: Number(item.price_cents),
      duration_minutes: Number(item.duration_minutes)
    }));

    v11RenderProcedures();
  }

  function v11ResetProcedures() {
    v11Procedures.rows = [];
    v11Procedures.historical = [];
    v11Procedures.readOnly = false;
    v11RenderProcedures();
  }

  function v11RenderProcedures() {
    const container = $("#procedure-items");
    container.replaceChildren();

    v11Procedures.rows.forEach((item, index) => {
      const row = document.createElement("div");
      row.className = "v11-procedure-row";

      const nameLabel = document.createElement("label");
      nameLabel.textContent = "Procedimento";

      const name = document.createElement("input");
      name.type = "text";
      name.value = item.procedure_name;
      name.readOnly = true;
      nameLabel.append(name);

      const priceLabel = document.createElement("label");
      priceLabel.textContent = "Valor (R$)";

      const price = document.createElement("input");
      price.type = "number";
      price.min = "0";
      price.max = "1000000";
      price.step = "0.01";
      price.required = true;
      price.value = (item.price_cents / 100).toFixed(2);
      price.disabled = v11Procedures.readOnly;

      price.addEventListener("input", () => {
        try {
          item.price_cents = centsFromInput(price.value);
        } catch {
          item.price_cents = NaN;
        }
        v11UpdateProcedureTotals();
      });

      priceLabel.append(price);

      const durationLabel = document.createElement("label");
      durationLabel.textContent = "Duracao (min)";

      const duration = document.createElement("input");
      duration.type = "number";
      duration.min = "5";
      duration.max = "720";
      duration.step = "1";
      duration.required = true;
      duration.value = String(item.duration_minutes);
      duration.disabled = v11Procedures.readOnly;

      duration.addEventListener("input", () => {
        item.duration_minutes = duration.value === ""
          ? NaN
          : Number(duration.value);

        v11UpdateProcedureTotals();
      });

      durationLabel.append(duration);

      const remove = document.createElement("button");
      remove.type = "button";
      remove.className = "danger-quiet";
      remove.textContent = "Remover";
      remove.disabled = v11Procedures.readOnly;

      remove.addEventListener("click", () => {
        if (v11Procedures.readOnly) return;
        v11Procedures.rows.splice(index, 1);
        v11RenderProcedures();
      });

      row.append(nameLabel, priceLabel, durationLabel, remove);
      container.append(row);
    });

    $("#add-procedure-item").disabled =
      v11Procedures.readOnly ||
      v11Procedures.rows.length >= 20;

    v11UpdateProcedureTotals();
  }

  function fillChoices() {
    const client = $("#entry-client"), procedure = $("#entry-procedure"); client.replaceChildren();
    const create = document.createElement("option"); create.value = "new"; create.textContent = "＋ Cadastrar novo cliente"; client.append(create);
    state.clients.forEach(c => { const o = document.createElement("option"); o.value = c.id; o.textContent = `${c.name}${c.active ? "" : " (inativo)"}`; client.append(o); });
    procedure.replaceChildren(); const none = document.createElement("option"); none.value = ""; none.textContent = "Selecione um procedimento"; procedure.append(none);
    state.procedures.filter(p => p.active).forEach(p => { const o = document.createElement("option"); o.value = p.id; o.textContent = `${p.name} · ${fmtCurrency(p.price_cents)}`; procedure.append(o); });
  }
  function setEntryKind(kind) {
    batchPanel.hidden = kind !== "appointment" || Boolean(v11EditedEntry);
    entryForm.elements.amount.readOnly = kind === "appointment";
    entryForm.elements.duration.readOnly = kind === "appointment"; entryForm.elements.entry_kind.value = kind; entryForm.elements.duration.step = kind === "appointment" ? "1" : "5"; entryForm.elements.duration.max = kind === "block" ? "129600" : "720"; $$(".appointment-only", entryForm).forEach(x => x.hidden = kind !== "appointment"); $$(".new-client-fields", entryForm).forEach(x => x.hidden = kind !== "appointment" || $("#entry-client").value !== "new"); $$(".block-only", entryForm).forEach(x => x.hidden = kind !== "block"); }
  function updateEnd() { const [h,m] = (entryForm.elements.start.value || "00:00").split(":").map(Number); const duration = Number(entryForm.elements.duration.value) || 0; const total = h * 60 + m + duration; const endDate = addDays(entryForm.elements.date.value || state.date, Math.floor(total / 1440)); const endTime = `${String(Math.floor(total/60)%24).padStart(2,"0")}:${String(total%60).padStart(2,"0")}`; entryForm.elements.end_display.value = total >= 1440 ? `${endDate} ${endTime}` : endTime; }
  function openEntry(date = state.date) {
    if (v11Saving) return;
    v11EntryEpoch++;
    v11EntryReady = true;
    v11Booking = null;
    v11ResetExtras();
    v11ResetProcedures();
    for (const el of $$('input:not([type="hidden"]),select,textarea',entryForm)) {
      el.disabled = false;
    }
    $("button[type=submit]",entryForm).hidden = false;
    entryForm.reset(); entryForm.elements.id.value = ""; entryForm.elements.date.value = date; entryForm.elements.start.value = "09:00"; entryForm.elements.duration.value = "60"; entryForm.elements.amount.value = "0";
    $("#entry-heading").textContent = "Novo atendimento"; $("#delete-entry").hidden = true; $("#entry-whatsapp").hidden = true; $("#entry-financial").hidden = true; fillChoices(); setEntryKind("appointment"); updateEnd(); clearErr(entryForm); entryDialog.showModal();
  }
  async function editEntry(entry) {
    if (v11Saving) return;
    const epoch = ++v11EntryEpoch;
    const authEpoch = state.authEpoch;

    v11EntryReady = false;
    v11ResetExtras();
    v11EditedEntry = {...entry};
    v11ResetProcedures();
    entryForm.reset(); fillChoices(); entryForm.elements.id.value = entry.id; entryForm.elements.entry_kind.value = entry.kind;
    entryForm.elements.date.value = localDate(entry.starts_at); entryForm.elements.start.value = localTime(entry.starts_at); entryForm.elements.duration.value = Math.max(5, Math.round((new Date(entry.ends_at) - new Date(entry.starts_at)) / 60000));
    entryForm.elements.status.value = entry.status; entryForm.elements.notes.value = entry.notes || ""; entryForm.elements.client_id.value = entry.client_id || "new";
    entryForm.elements.procedure_id.value = entry.procedure_id || ""; entryForm.elements.amount.value = ((entry.amount_cents || 0)/100).toFixed(2); entryForm.elements.cancellation_reason.value=entry.cancellation_reason||""; entryForm.elements.block_title.value = entry.title;
    const c = clientById(entry.client_id); if (c) { entryForm.elements.client_name.value = c.name; entryForm.elements.client_phone.value = c.phone || ""; }
    $("#entry-heading").textContent = entry.kind === "block" ? "Editar bloqueio" : "Detalhes do atendimento"; $("#delete-entry").hidden = entry.kind !== "block"; $("#entry-whatsapp").hidden=entry.kind!=="appointment"||!c?.phone; $("#entry-financial").hidden=true;
    const terminal=entry.kind==="appointment"&&["cancelled","no_show"].includes(entry.status); for(const el of $$('input:not([type="hidden"]),select,textarea',entryForm))el.disabled=terminal; $("button[type=submit]",entryForm).hidden=terminal;
    setEntryKind(entry.kind); updateEnd(); clearErr(entryForm); entryDialog.showModal();
    const submit = $("button[type=submit]", entryForm);
    submit.disabled = true;

    if (entry.kind === "block") {
      v11EntryReady = true;
      entryForm.elements.entry_kind.disabled = true;
      submit.disabled = false;
      return;
    }

    $("#add-procedure-item").disabled = true;

    try {
      const items = await api(
        "rpc/agenda_get_appointment_items",
        {
          method: "POST",
          body: {p_entry_id: entry.id}
        }
      );

      if (epoch !== v11EntryEpoch ||
          authEpoch !== state.authEpoch ||
          !state.session ||
          !entryDialog.open ||
          entryForm.elements.id.value !== entry.id) {
        return;
      }

      if (entry.status === "completed") {
        const balance = await api("rpc/agenda_get_financial_balance",{method:"POST",body:{p_entry_id:entry.id}});
        if(epoch!==v11EntryEpoch||authEpoch!==state.authEpoch||!entryDialog.open)return;
        if(balance?.entry_id!==entry.id||balance.status!=="completed"||balance.revision!==entry.revision||!Number.isSafeInteger(balance.received_cents)||balance.received_cents<0||!Number.isSafeInteger(balance.discount_cents)||balance.discount_cents<0)throw new Error("Saldo alterado. Reabra o atendimento.");
        v11Correction=balance;
        correctionDiscount.value=(balance.discount_cents/100).toFixed(2);
        correctionInfo.textContent=`Recebido anteriormente: ${fmtCurrency(balance.received_cents)}. Pagamentos originais serão preservados.`;
        correctionPanel.hidden=false;
        entryForm.elements.status.disabled=true;
        entryForm.elements.cancellation_reason.disabled=true;
        $("#entry-heading").textContent="Corrigir atendimento finalizado";
      }
      v11LoadHistoricalProcedures(items, terminal);
      v11EntryReady = true;
      submit.disabled = terminal;
      entryForm.elements.entry_kind.disabled = true;

      await renderEntryFinancial(entry);

    } catch (err) {
      if (epoch !== v11EntryEpoch ||
          authEpoch !== state.authEpoch ||
          !entryDialog.open) return;

      v11EntryReady = false;
      submit.disabled = true;

      showErr(
        entryForm,
        "Nao foi possivel carregar os procedimentos historicos. " +
        err.message
      );
    }
  }
  $("#entry-whatsapp").addEventListener("click",()=>composeMessage(clientById(entryForm.elements.client_id.value),state.entries.find(x=>x.id===entryForm.elements.id.value)));
  entryDialog.addEventListener("close", () => {
    if (entryDialog.open) return;
    v11EntryEpoch++;
    v11EntryReady = false;
    v11ResetExtras();
    v11ResetProcedures();
  });

  $("#quick-add").addEventListener("click", () => openEntry());
  $("#entry-client").addEventListener("change", () => setEntryKind(entryForm.elements.entry_kind.value));
  entryForm.elements.entry_kind.addEventListener("change", e => { setEntryKind(e.target.value); $("#entry-heading").textContent = e.target.value === "block" ? "Novo bloqueio" : "Novo atendimento"; });
  $("#add-procedure-item").addEventListener("click", () => {
    clearErr(entryForm);

    try {
      v11AddProcedure($("#entry-procedure").value);
      $("#entry-procedure").value = "";
    } catch (err) {
      showErr(entryForm, err.message);
    }
  });
  entryForm.elements.start.addEventListener("input", updateEnd); entryForm.elements.duration.addEventListener("input", updateEnd);
  entryForm.elements.date.addEventListener("change", updateEnd);
  entryForm.addEventListener("submit", async e => {
    e.preventDefault();
    if (v11Saving || !v11EntryReady) return;
    clearErr(entryForm);
    const submit = $("button[type=submit]", entryForm);
    const f = entryForm.elements, current = v11EditedEntry;
    const epoch = state.authEpoch;
    v11Saving = true; submit.disabled = true;
    try {
      if (f.id.value && (!current || !Number.isSafeInteger(current.revision) || current.revision < 0)) throw new Error("Recarregue a agenda antes de editar.");
      const kind = f.entry_kind.value;
      if (current && current.kind !== kind) throw new Error("Nao e permitido alterar o tipo do registro.");
      if (!f.date.value || !/^\d{2}:\d{2}$/.test(f.start.value)) throw new Error("Confira data e horario.");
      const starts = localISO(f.date.value, f.start.value);
      if (kind === "block") {
        const duration = Number(f.duration.value), title = f.block_title.value.trim();
        if (!Number.isInteger(duration) || duration < 5 || duration > 129600 || !title) throw new Error("Confira os dados do bloqueio.");
        await api("rpc/agenda_block", {method:"POST",body:{p_id:current?.id || crypto.randomUUID(),p_revision:current?.revision ?? null,p_start:starts,p_end:new Date(Date.parse(starts)+duration*60000).toISOString(),p_title:title,p_remove:false}});
      } else {
        const queuedOnly = !current && v11Drafts.length > 0 && !v11Procedures.rows.length;
        const selection = queuedOnly ? [] : v11ProcedureSelection(), totals = v11ProcedureTotals();
        const notes = f.notes.value.trim() || null;
        const status = f.status.value;
        if (current) {
          if (["cancelled","no_show"].includes(current.status)) throw new Error("Registro protegido.");
          if (current.status === "completed") {
            const balance=v11Correction;
            if(!balance||balance.revision!==current.revision||f.client_id.value==="new")throw new Error("Reabra o atendimento e selecione uma cliente cadastrada.");
            const reason=correctionReason.value.trim(), discount=centsFromInput(correctionDiscount.value);
            if(!reason||reason.length>1000||discount>totals.amount_cents)throw new Error("Confira a justificativa e o desconto.");
            const net=totals.amount_cents-discount;
            const body={p_entry_id:current.id,p_expected_revision:balance.revision,p_client_id:f.client_id.value,p_starts_at:starts,p_selection:selection,p_expected_amount_cents:totals.amount_cents,p_expected_duration_minutes:totals.duration_minutes,p_discount_cents:discount,p_expected_received_cents:balance.received_cents,p_reason:reason,p_confirm_adjustment:true,p_notes:notes};
            const fingerprint=JSON.stringify(body);
            if(v11CorrectionRequest&&v11CorrectionRequest.fingerprint!==fingerprint)throw new Error("Correção anterior sem confirmação. Confira o registro antes de alterar.");
            if(!confirm(`Confirmar correção auditada? Novo valor líquido: ${fmtCurrency(net)}. Recebido: ${fmtCurrency(balance.received_cents)}. Crédito: ${fmtCurrency(Math.max(0,balance.received_cents-net))}. Pendente: ${fmtCurrency(Math.max(0,net-balance.received_cents))}. Fechamentos anteriores serão preservados com ajustes registrados.`))return;
            if(!v11CorrectionRequest)v11CorrectionRequest={fingerprint,id:crypto.randomUUID()};
            await api("rpc/agenda_correct_completed",{method:"POST",body:{...body,p_operation_id:v11CorrectionRequest.id}});
            v11CorrectionRequest=null;
          } else if (status !== current.status) {
            if (!confirm("Alterar somente o status? Outras edicoes devem ser salvas separadamente.")) return;
            if (status === "completed") { await openCompletion(current,true); return; }
            const reason = f.cancellation_reason.value.trim() || null;
            if (status === "cancelled" && !reason) throw new Error("Informe o motivo do cancelamento.");
            await api("rpc/agenda_change_status",{method:"POST",body:{p_id:current.id,p_revision:current.revision,p_status:status,p_reason:reason}});
          } else {
            if (f.client_id.value === "new") throw new Error("Cadastre a cliente antes de editar o atendimento.");
            await api("rpc/agenda_edit_appointment",{method:"POST",body:{p_entry_id:current.id,p_expected_revision:current.revision,p_client_id:f.client_id.value,p_starts_at:starts,p_selection:selection,p_expected_amount_cents:totals.amount_cents,p_expected_duration_minutes:totals.duration_minutes,p_notes:notes}});
          }
        } else {
          const isNew = f.client_id.value === "new";
          const name = isNew ? f.client_name.value.trim() : null;
          if (isNew && !name) throw new Error("Informe o nome da cliente.");
          const phone = isNew ? normalizePhone(f.client_phone.value) : null;
          if(status!=="scheduled")throw new Error("Novos horários devem começar aguardando confirmação.");
          const appointments=[...v11Drafts,...(queuedOnly?[]:[{starts_at:starts,selection,...totals,notes}])];
          if(appointments.length<1||appointments.length>20)throw new Error("Limite de 20 horários por lote.");
          const draft = {client:isNew ? "new" : f.client_id.value,name,phone,appointments};
          const fingerprint = JSON.stringify(draft);
          if (v11Booking && v11Booking.fingerprint !== fingerprint) throw new Error("Pedido anterior sem confirmacao. Recarregue a agenda e confira antes de alterar.");
          if (!v11Booking) v11Booking = {fingerprint,operation:crypto.randomUUID(),entries:appointments.map(()=>crypto.randomUUID()),client:isNew ? crypto.randomUUID() : f.client_id.value};
          const booking = v11Booking;
          await api("rpc/agenda_book_batch",{method:"POST",body:{p_operation_id:booking.operation,p_client_id:booking.client,p_name:name,p_phone:phone,p_appointments:appointments.map((item,i)=>({...item,entry_id:booking.entries[i]}))}});
          v11Booking = null;
          await loadClients();
        }
      }
      if (epoch !== state.authEpoch) return;
      entryDialog.close(); await refreshCalendar(); showMessage($("#app-message"), "Horario salvo.");
    } catch (err) { if (epoch === state.authEpoch) showErr(entryForm,err.message || "Nao foi possivel salvar."); }
    finally { v11Saving = false; submit.disabled = false; }
  });
  $("#delete-entry").addEventListener("click", async () => {
    const current = state.entries.find(x => x.id === entryForm.elements.id.value);
    if (v11Saving || current?.kind !== "block" || !Number.isSafeInteger(current.revision)) return;
    if (!confirm("Excluir este bloqueio permanentemente?")) return;
    v11Saving = true;
    try { await api("rpc/agenda_block",{method:"POST",body:{p_id:current.id,p_revision:current.revision,p_start:null,p_end:null,p_title:null,p_remove:true}}); entryDialog.close(); await refreshCalendar(); }
    catch (err) { showErr(entryForm,err.message); }
    finally { v11Saving = false; }
  });
  async function renderEntryFinancial(entry){const box=$("#entry-financial");try{const payments=await api(`appointment_payments?select=amount_cents,method,received_at,received_at_is_estimated&entry_id=eq.${encodeURIComponent(entry.id)}&order=received_at.asc`)||[];const received=payments.reduce((n,p)=>n+p.amount_cents,0),due=Math.max(0,(entry.amount_cents||0)-(entry.discount_cents||0));box.replaceChildren();box.hidden=false;textNode(box,"p",`Valor original ${fmtCurrency(entry.amount_cents)} · desconto ${fmtCurrency(entry.discount_cents||0)} · recebido ${fmtCurrency(received)} · pendente ${fmtCurrency(Math.max(0,due-received))}`,"muted");if(entry.status==="completed"&&due>received){const b=document.createElement("button");b.type="button";b.className="secondary";b.textContent="Registrar recebimento";b.addEventListener("click",()=>openCompletion(entry,false));box.append(b);}payments.forEach(p=>{const dateLabel=p.received_at_is_estimated?"data original desconhecida (legado)":localDate(p.received_at);textNode(box,"p",`${fmtCurrency(p.amount_cents)} · ${{pix:"Pix",cash:"Dinheiro",debit:"Débito",credit:"Crédito",legacy:"legado"}[p.method]||p.method} · ${dateLabel}`);});}catch(err){showMessage($("#app-message"),err.message,true);}}
  const completionDialog=$("#completion-dialog"),completionForm=$("#completion-form"),paymentParts=$("#payment-parts");
  function addPaymentPart(method="pix",amount=""){const row=document.createElement("div");row.className="payment-part";const select=document.createElement("select");select.setAttribute("aria-label","Forma de pagamento desta parte");[["pix","Pix"],["cash","Dinheiro"],["debit","Cartão de débito"],["credit","Cartão de crédito"]].forEach(([v,label])=>{const o=document.createElement("option");o.value=v;o.textContent=label;select.append(o);});select.value=method;const input=document.createElement("input");input.type="number";input.min="0";input.step="0.01";input.placeholder="Valor recebido (R$)";input.value=amount;input.setAttribute("aria-label","Valor recebido em reais");const remove=document.createElement("button");remove.type="button";remove.className="danger-quiet";remove.textContent="Remover";remove.addEventListener("click",()=>{row.remove();updatePaymentBalance();});input.addEventListener("input",updatePaymentBalance);row.append(select,input,remove);paymentParts.append(row);}
  function entryById(id){return state.entries.find(x=>x.id===id)||state.financeEntries.find(x=>x.id===id)||state.closeEntries.find(x=>x.id===id);}
  function updatePaymentBalance(){const e=v11PaymentSnapshot;if(!e)return;let discount=0;try{discount=centsFromInput(completionForm.elements.discount.value||"0");}catch{}const due=Math.max(0,e.amount_cents-discount),parts=$$(".payment-part input",paymentParts).reduce((n,x)=>n+(Number(x.value)||0)*100,0);$("#payment-remaining").textContent=`Valor final ${fmtCurrency(due)} · informado agora ${fmtCurrency(Math.round(parts))} · recebido anteriormente ${fmtCurrency(Number(completionForm.dataset.received)||0)}`;}
  let v11PaymentSnapshot = null;
  let v11PaymentOpening = false;
  async function openCompletion(entry, finalize) {
    if (v11PaymentOpening || completionDialog.open) return;
    v11PaymentOpening = true;
    v11PaymentSnapshot = null;
    const epoch = state.authEpoch;
    try {
      const balance = await api("rpc/agenda_get_financial_balance", {
        method: "POST", body: {p_entry_id: entry.id}
      });
      if (epoch !== state.authEpoch || !state.session) return;
      if (!balance || balance.entry_id !== entry.id ||
          !Number.isSafeInteger(balance.revision) || balance.revision < 0 ||
          !Number.isSafeInteger(balance.received_cents) || balance.received_cents < 0 ||
          !Number.isSafeInteger(balance.amount_cents) ||
          !Number.isSafeInteger(balance.discount_cents)) {
        throw new Error("Saldo financeiro inválido. Recarregue o atendimento.");
      }
      if (finalize ? !["scheduled", "confirmed"].includes(balance.status) :
          balance.status !== "completed" || balance.pending_cents <= 0) {
        throw new Error("O atendimento mudou. Recarregue a agenda.");
      }
      v11PaymentSnapshot = {...balance, authEpoch: epoch};
      completionForm.reset();
      completionForm.elements.entry_id.value = entry.id;
      completionForm.dataset.finalize = String(finalize);
      completionForm.dataset.operationId = crypto.randomUUID();
      completionForm.dataset.received = String(balance.received_cents);
      completionForm.elements.original.value = fmtCurrency(balance.amount_cents);
      completionForm.elements.discount.value = (balance.discount_cents / 100).toFixed(2);
      completionForm.elements.discount.disabled = !finalize;
      completionForm.elements.financial_status.value = "received";
      completionForm.elements.payment_method.value = "pix";
      paymentParts.replaceChildren();
      addPaymentPart("pix", "");
      completionForm.elements.notes.value = finalize ? entry.financial_notes || "" : "";
      const c = clientById(entry.client_id);
      $("#completion-summary").textContent = `${c?.name || "Cliente"} · ${entry.title} · ${localDate(entry.starts_at)} às ${localTime(entry.starts_at)}`;
      clearErr(completionForm);
      updatePaymentBalance();
      completionDialog.showModal();
    } catch (err) {
      v11PaymentSnapshot = null;
      if (epoch === state.authEpoch) showMessage($("#app-message"), err.message, true);
    } finally {
      v11PaymentOpening = false;
    }
  }
  completionDialog.addEventListener("close", () => {
    if (!completionDialog.open) v11PaymentSnapshot = null;
  });
  $("#add-payment-part").addEventListener("click",()=>addPaymentPart());completionForm.elements.discount.addEventListener("input",updatePaymentBalance);completionForm.elements.financial_status.addEventListener("change",()=>{if(completionForm.elements.financial_status.value==="pending")paymentParts.replaceChildren();else if(!paymentParts.children.length)addPaymentPart();updatePaymentBalance();});
  completionForm.elements.payment_method.addEventListener("change",()=>{const rows=$$(".payment-part select",paymentParts);if(rows.length===1&&completionForm.elements.payment_method.value!=="mixed")rows[0].value=completionForm.elements.payment_method.value;});
  completionForm.addEventListener("submit",async e=>{e.preventDefault();clearErr(completionForm);const save=$("button[type=submit]",completionForm);if(save.disabled)return;save.disabled=true;try{const entry=v11PaymentSnapshot;if(!entry || entry.authEpoch!==state.authEpoch || entry.entry_id!==completionForm.elements.entry_id.value || !completionDialog.open)throw new Error("Recarregue o atendimento e tente novamente.");const finalize=completionForm.dataset.finalize==="true",discount=finalize?centsFromInput(completionForm.elements.discount.value||"0"):entry.discount_cents||0,due=entry.amount_cents-discount,receivedBefore=Number(completionForm.dataset.received)||0,parts=$$(".payment-part",paymentParts).map(row=>({method:$("select",row).value,raw:$("input",row).value.trim()})).filter(x=>x.raw!=="").map(x=>({method:x.method,amount_cents:centsFromInput(x.raw)})).filter(x=>x.amount_cents>0),now=parts.reduce((n,x)=>n+x.amount_cents,0),total=receivedBefore+now,financial=completionForm.elements.financial_status.value;if(total>due)throw new Error("O total recebido não pode superar o valor final.");if(financial==="received"&&total!==due)throw new Error("Para marcar como recebido, informe o valor total.");if(financial==="pending"&&now!==0)throw new Error("Remova os recebimentos para marcar como pendente.");if(financial==="partial"&&(total<=0||total>=due))throw new Error("O recebimento parcial deve ser maior que zero e menor que o valor final.");if(completionForm.elements.payment_method.value==="mixed"&&new Set(parts.map(x=>x.method)).size<2&&now>0)throw new Error("Pagamento misto precisa de pelo menos duas formas diferentes.");if(completionForm.elements.payment_method.value!=="mixed"&&parts.some(x=>x.method!==completionForm.elements.payment_method.value))throw new Error("A forma escolhida deve corresponder aos valores informados.");if(!finalize&&now<=0)throw new Error("Informe um recebimento maior que zero.");await api("rpc/agenda_record_payments_v11",{method:"POST",body:{p_entry_id:entry.entry_id,p_expected_revision:entry.revision,p_expected_received_cents:entry.received_cents,p_operation_id:completionForm.dataset.operationId,p_payments:parts,p_discount_cents:discount,p_notes:completionForm.elements.notes.value.trim()||null,p_finalize:finalize}});completionDialog.close();if(entryDialog.open)entryDialog.close();await refreshCalendar();if(state.page==="financeiro")await loadFinance();showMessage($("#app-message"),finalize?"Atendimento finalizado e valores registrados.":"Recebimento registrado.");}catch(err){showErr(completionForm,err.message);}finally{save.disabled=false;}});

  function textNode(parent, tag, value, className) { const n = document.createElement(tag); n.textContent = escText(value); if (className) n.className = className; parent.append(n); return n; }
  function renderClients() {
    const list = $("#clients-list"), term = $("#client-search").value.trim().toLocaleLowerCase("pt-BR"); list.replaceChildren();
    state.clients.filter(c => c.active && `${c.name} ${c.phone || ""}`.toLocaleLowerCase("pt-BR").includes(term)).forEach(c => {
      const card = document.createElement("article"); card.className = "record-card"; const info = document.createElement("div"); textNode(info,"h3",c.name); textNode(info,"p",c.phone || "Telefone não informado");
      const actions = document.createElement("div"); actions.className = "record-actions"; const history = document.createElement("button"); history.className = "secondary"; history.textContent = "Histórico"; history.addEventListener("click", () => showHistory(c)); const whatsapp=document.createElement("button");whatsapp.type="button";whatsapp.className="secondary";whatsapp.textContent="WhatsApp";whatsapp.disabled=!c.phone;whatsapp.addEventListener("click",()=>composeMessage(c)); const edit = document.createElement("button"); edit.className = "secondary"; edit.textContent = "Editar"; edit.addEventListener("click", () => editClient(c)); const archive = document.createElement("button"); archive.className = "danger-quiet"; archive.textContent = "Excluir / arquivar"; archive.addEventListener("click", () => archiveClient(c)); actions.append(history,whatsapp,edit,archive); card.append(info,actions); list.append(card);
    }); if (!list.children.length) textNode(list,"p","Nenhuma cliente encontrada.","muted");
  }
  $("#client-search").addEventListener("input", renderClients);
  const clientDialog = $("#client-dialog"), clientForm = $("#client-form");
  function editClient(c) { clientForm.reset(); clientForm.elements.id.value = c?.id || ""; clientForm.elements.name.value = c?.name || ""; clientForm.elements.phone.value = c?.phone || ""; clientForm.elements.notes.value = c?.notes || ""; $("#client-heading").textContent = c ? "Editar cliente" : "Novo cliente"; clearErr(clientForm); clientDialog.showModal(); }
  $("#new-client").addEventListener("click", () => editClient());
  clientForm.addEventListener("submit", async e => { e.preventDefault(); clearErr(clientForm); const f=clientForm.elements; try { const rawPhone=f.phone.value.trim(),body={ name:f.name.value.trim(), phone:rawPhone?normalizePhone(rawPhone):null, notes:f.notes.value.trim()||null, active:true }; if (!body.name) throw new Error("Informe o nome."); if(f.id.value) await api(`clients?id=eq.${encodeURIComponent(f.id.value)}`,{method:"PATCH",body,prefer:"return=minimal"}); else await api("clients",{method:"POST",body,prefer:"return=minimal"}); clientDialog.close(); await loadClients(); renderClients(); } catch(err) { showErr(clientForm,err.message); } });
  let v11RemovingClient=false;
  async function archiveClient(c) {
    if(v11RemovingClient||!confirm(`Remover ${c.name}? Sem histórico, o cadastro será excluído definitivamente. Com histórico, será apenas arquivado.`))return;
    const epoch=state.authEpoch; v11RemovingClient=true;
    try {
      const result=await api("rpc/agenda_remove_client",{method:"POST",body:{p_client_id:c.id,p_confirm:true}});
      if(epoch!==state.authEpoch)return;
      if(!["deleted","archived"].includes(result))throw new Error("Resultado não confirmado. Recarregue os clientes.");
      await loadClients(); if(epoch!==state.authEpoch)return;
      renderClients(); $("#client-history").hidden=true; $("#client-history").replaceChildren();
      showMessage($("#app-message"),result==="deleted"?"Cadastro excluído.":"Cliente arquivada; histórico preservado.");
    }catch(err){if(epoch===state.authEpoch)showMessage($("#app-message"),err.message,true);}
    finally{v11RemovingClient=false;}
  }
  async function showHistory(c) {
    try {
      const query=new URLSearchParams({select:"*",client_id:`eq.${c.id}`,order:"starts_at.desc"}); const items=await api(`calendar_entries?${query}`)||[]; const box=$("#client-history"); box.replaceChildren(); box.hidden=false; textNode(box,"h2",`Histórico · ${c.name}`,"subheading");
      if(!items.length) { textNode(box,"p","Sem atendimentos registrados.","muted"); return; }
      const table=document.createElement("table"), head=document.createElement("thead"), hr=document.createElement("tr"); ["Data","Procedimento","Status","Valor"].forEach(x=>textNode(hr,"th",x)); head.append(hr); table.append(head); const body=document.createElement("tbody");
      items.forEach(item=>{const row=document.createElement("tr"); textNode(row,"td",`${localDate(item.starts_at)} ${localTime(item.starts_at)}`); textNode(row,"td",item.title); textNode(row,"td",statusLabels[item.status]||item.status); textNode(row,"td",fmtCurrency(item.amount_cents)); body.append(row);}); table.append(body); box.append(table);
    } catch(err) { showMessage($("#app-message"),err.message,true); }
  }

  function renderProcedures() {
    const list=$("#procedures-list"); list.replaceChildren(); state.procedures.forEach(p=>{const card=document.createElement("article");card.className="record-card";const info=document.createElement("div");const title=textNode(info,"h3",p.name);const swatch=document.createElement("span");swatch.className="color-swatch";applyColorClass(swatch,p.color,"procedure-color-");title.prepend(swatch);textNode(info,"p",`${fmtCurrency(p.price_cents)} · ${p.duration_minutes} min${p.active?"":" · Arquivado"}`);const actions=document.createElement("div");actions.className="record-actions";const edit=document.createElement("button");edit.className="secondary";edit.textContent="Editar";edit.addEventListener("click",()=>editProcedure(p));actions.append(edit);if(p.active){const archive=document.createElement("button");archive.className="danger-quiet";archive.textContent="Arquivar";archive.addEventListener("click",()=>archiveProcedure(p));actions.append(archive);}card.append(info,actions);list.append(card);});if(!list.children.length)textNode(list,"p","Nenhum procedimento cadastrado.","muted");
  }
  const procedureDialog=$("#procedure-dialog"), procedureForm=$("#procedure-form");
  function editProcedure(p){procedureForm.reset();procedureForm.dataset.active=p?String(Boolean(p.active)):"true";procedureForm.elements.id.value=p?.id||"";procedureForm.elements.name.value=p?.name||"";procedureForm.elements.price.value=p?(p.price_cents/100).toFixed(2):"";procedureForm.elements.duration.value=p?.duration_minutes||60;procedureForm.elements.color.value=p?.color||"#C07E83";$("#procedure-heading").textContent=p?"Editar procedimento":"Novo procedimento";clearErr(procedureForm);procedureDialog.showModal();}
  $("#new-procedure").addEventListener("click",()=>editProcedure());
  procedureForm.addEventListener("submit",async e=>{e.preventDefault();clearErr(procedureForm);const f=procedureForm.elements,duration=Number(f.duration.value);try{if(!Number.isInteger(duration)||duration<5||duration>720)throw new Error("Duração deve ser de 5 a 720 minutos.");const body={name:f.name.value.trim(),price_cents:centsFromInput(f.price.value),duration_minutes:duration,color:f.color.value,active:procedureForm.dataset.active!=="false"};if(!body.name)throw new Error("Informe o nome do procedimento.");if(f.id.value)await api(`procedures?id=eq.${encodeURIComponent(f.id.value)}`,{method:"PATCH",body,prefer:"return=minimal"});else await api("procedures",{method:"POST",body,prefer:"return=minimal"});procedureDialog.close();await loadProcedures();renderProcedures();}catch(err){showErr(procedureForm,err.message);}});
  async function archiveProcedure(p){if(!confirm(`Arquivar ${p.name}? Os atendimentos existentes serão preservados.`))return;try{await api(`procedures?id=eq.${encodeURIComponent(p.id)}`,{method:"PATCH",body:{active:false},prefer:"return=minimal"});await loadProcedures();renderProcedures();}catch(err){showMessage($("#app-message"),err.message,true);}}

  function financeRange() { const d= $("#finance-date").value || state.date; if(state.financePeriod==="day")return[d,addDays(d,1)];if(state.financePeriod==="week"){const s=startOfWeek(d);return[s,addDays(s,7)];}const y=+d.slice(0,4),m=+d.slice(5,7),s=`${y}-${String(m).padStart(2,"0")}-01`,end=new Date(y,m,1);return[s,`${end.getFullYear()}-${String(end.getMonth()+1).padStart(2,"0")}-01`]; }
  async function loadFinance(){$("#finance-summary").replaceChildren();$("#finance-list").replaceChildren();if(!$("#finance-date").value)$("#finance-date").value=state.date;const [a,b]=financeRange(),from=encodeURIComponent(localISO(a)),to=encodeURIComponent(localISO(b));state.financeEntries=await loadEntries(a,b);const ids=state.financeEntries.filter(x=>x.kind==="appointment").map(x=>x.id),periodPayments=await api(`appointment_payments?select=amount_cents&received_at=gte.${from}&received_at=lt.${to}&received_at_is_estimated=eq.false`)||[],legacyPayments=await api("appointment_payments?select=amount_cents&received_at_is_estimated=eq.true")||[];state.financePayments=ids.length?((await api(`appointment_payments?select=entry_id,amount_cents,method,received_at,received_at_is_estimated&entry_id=in.(${ids.join(",")})`))||[]):[];state.financeReceivedCents=periodPayments.reduce((n,p)=>n+p.amount_cents,0);state.financeLegacyCents=legacyPayments.reduce((n,p)=>n+p.amount_cents,0);renderFinance();}
  function renderFinance(){const [periodStart,periodEnd]=financeRange();const valid=state.financeEntries.filter(e=>e.kind==="appointment"&&e.status!=="cancelled"&&localDate(e.starts_at)>=periodStart&&localDate(e.starts_at)<periodEnd),done=valid.filter(e=>e.status==="completed"),paymentsById=new Map();state.financePayments.forEach(p=>paymentsById.set(p.entry_id,(paymentsById.get(p.entry_id)||0)+p.amount_cents));const received=state.financeReceivedCents,pending=done.reduce((n,e)=>n+Math.max(0,e.amount_cents-(e.discount_cents||0)-(paymentsById.get(e.id)||0)),0),billed=done.reduce((n,e)=>n+Math.max(0,e.amount_cents-(e.discount_cents||0)),0);const metrics=$("#finance-summary");metrics.replaceChildren();[["Atendimentos realizados",String(done.length)],["Recebido no período (data conhecida)",fmtCurrency(received)],["Legado sem data conhecida",fmtCurrency(state.financeLegacyCents)],["Valores pendentes",fmtCurrency(pending)],["Faturamento realizado",fmtCurrency(billed)]].forEach(([label,value])=>{const card=document.createElement("div");card.className="metric";textNode(card,"span",label);textNode(card,"strong",value);metrics.append(card);});const list=$("#finance-list");list.replaceChildren();valid.sort((a,b)=>a.starts_at.localeCompare(b.starts_at)).forEach(entry=>{const card=document.createElement("article");card.className="record-card";const info=document.createElement("div");textNode(info,"h3",entryLabel(entry));textNode(info,"p",`${localDate(entry.starts_at)} · ${localTime(entry.starts_at)} · ${statusLabels[entry.status]||entry.status}`);const got=paymentsById.get(entry.id)||0,due=Math.max(0,entry.amount_cents-(entry.discount_cents||0));const value=document.createElement("div");value.className="record-actions";textNode(value,"strong",entry.status==="completed"?`${fmtCurrency(due)} · recebido ${fmtCurrency(got)} · pendente ${fmtCurrency(Math.max(0,due-got))}`:fmtCurrency(entry.amount_cents));if(entry.status==="completed"&&got<due){const button=document.createElement("button");button.type="button";button.className="secondary";button.textContent="Receber";button.addEventListener("click",()=>openCompletion(entry,false));value.append(button);}card.append(info,value);list.append(card);});if(!valid.length)textNode(list,"p","Nenhum atendimento neste período.","muted");}
  async function refreshFinance() {
    try {
      await loadFinance();
      if (state.page === "financeiro") showMessage($("#app-message"), "");
    } catch (err) {
      if (state.page === "financeiro") showMessage($("#app-message"), err.message, true);
    }
  }
  $("#finance-date").addEventListener("change",refreshFinance);
  $$("[data-period]").forEach(b=>b.addEventListener("click",()=>{$$("[data-period]").forEach(x=>x.classList.toggle("selected",x===b));state.financePeriod=b.dataset.period;refreshFinance();}));

  const closingDialog=$("#closing-dialog");
  async function checkPendingClosing(){if(!state.session||closingDialog.open||pendingCloseCheck)return;pendingCloseCheck=true;try{const pending=await api("rpc/agenda_pending_closings",{method:"POST",body:{}});if(pending?.length)await showClosing(pending[0].closing_date);}catch(err){showMessage($("#app-message"),`Não foi possível verificar o encerramento diário. ${err.message}`,true);}finally{pendingCloseCheck=false;}}
  async function showClosing(date){
    state.closeDate=date;const [a,b]=[date,addDays(date,1)];state.closeEntries=(await loadEntries(a,b)).filter(x=>x.kind==="appointment");
    const ids=state.closeEntries.map(x=>x.id),payments=ids.length?((await api(`appointment_payments?select=entry_id,amount_cents,method,received_at_is_estimated&entry_id=in.(${ids.join(",")})`))||[]):[];
    const totals=new Map(),byMethod=new Map();payments.forEach(p=>{totals.set(p.entry_id,(totals.get(p.entry_id)||0)+p.amount_cents);byMethod.set(p.method,(byMethod.get(p.method)||0)+p.amount_cents);});
    const waiting=state.closeEntries.filter(x=>["scheduled","confirmed","in_service"].includes(x.status)),done=state.closeEntries.filter(x=>x.status==="completed"),cancelled=state.closeEntries.filter(x=>x.status==="cancelled"),noShow=state.closeEntries.filter(x=>x.status==="no_show"),received=payments.filter(p=>p.received_at_is_estimated!==true).reduce((n,p)=>n+p.amount_cents,0),legacyReceived=payments.filter(p=>p.received_at_is_estimated===true).reduce((n,p)=>n+p.amount_cents,0),pendingAmount=done.reduce((n,x)=>n+Math.max(0,x.amount_cents-(x.discount_cents||0)-(totals.get(x.id)||0)),0),content=$("#closing-content");
    content.replaceChildren();$("#closing-heading").textContent=`Revisão de ${new Intl.DateTimeFormat("pt-BR",{timeZone:zone,dateStyle:"full"}).format(new Date(localISO(date)))}`;
    const summary=document.createElement("div");summary.className="metrics";[["Realizados",done.length],["Cancelados",cancelled.length],["Não atendidos",noShow.length],["Aguardando revisão",waiting.length],["Recebido (data conhecida)",fmtCurrency(received)],["Legado sem data conhecida",fmtCurrency(legacyReceived)],["Total pendente",fmtCurrency(pendingAmount)]].forEach(([label,value])=>{const card=document.createElement("div");card.className="metric";textNode(card,"span",label);textNode(card,"strong",String(value));summary.append(card);});content.append(summary);
    const methods=document.createElement("p");methods.className="muted";methods.textContent=`Recebimentos por forma: ${[["pix","Pix"],["cash","Dinheiro"],["debit","Débito"],["credit","Crédito"],["legacy","Legado sem data conhecida"]].map(([key,label])=>`${label} ${fmtCurrency(byMethod.get(key)||0)}`).join(" · ")}`;content.append(methods);
    const list=document.createElement("div");list.className="card-list";state.closeEntries.forEach(item=>{const card=document.createElement("article");card.className="record-card";const info=document.createElement("div"),client=clientById(item.client_id);textNode(info,"h3",`${localTime(item.starts_at)} · ${client?.name||item.title}`);textNode(info,"p",`${item.title} · ${statusLabels[item.status]||item.status} · ${fmtCurrency(item.amount_cents)}`);card.append(info);if(["scheduled","confirmed","in_service"].includes(item.status)){const review=document.createElement("button");review.type="button";review.className="secondary";review.textContent="Revisar atendimento";review.addEventListener("click",()=>{closingDialog.close();editEntry(item);});card.append(review);}list.append(card);});content.append(list);
    const err=$(".form-error",closingDialog);err.textContent=waiting.length?"Revise cada atendimento aguardando. Finalize, cancele ou marque como não atendido antes de concluir.":"";$("#close-day").disabled=waiting.length>0;$("#close-day").textContent=waiting.length?"Feche após a revisão":"Concluir fechamento";closingDialog.showModal();
  }
  $("#close-day").addEventListener("click",async()=>{if(!state.closeDate)return;const button=$("#close-day");button.disabled=true;try{const report=await api("rpc/agenda_close_day",{method:"POST",body:{p_date:state.closeDate}});$(".form-error",closingDialog).textContent=`Fechamento concluído. ${report.completed||0} realizados, ${report.cancelled||0} cancelados, ${report.no_show||0} não atendidos. Recebido com data conhecida ${fmtCurrency(report.received_cents||0)}, legado sem data ${fmtCurrency(report.legacy_received_cents||0)} e pendente ${fmtCurrency(report.pending_cents||0)}.`;button.textContent="Fechamento concluído";button.disabled=true;state.closeDate=null;showMessage($("#app-message"),"Fechamento diário registrado.");}catch(err){$(".form-error",closingDialog).textContent=err.message;button.disabled=false;}});
  entryDialog.addEventListener("close",()=>{if(state.session&&state.closeDate)setTimeout(()=>checkPendingClosing(),300);});
  closingDialog.addEventListener("close",()=>{if(state.session&&!state.closeDate)setTimeout(()=>checkPendingClosing(),250);});

  entryDialog.addEventListener("cancel",e=>{if(v11Saving||v11Booking||v11CorrectionRequest){e.preventDefault();showErr(entryForm,"Confira a operação pendente antes de fechar. Se necessário, recarregue e confira a agenda antes de reenviar.");}});
  $$(".close-dialog").forEach(b=>b.addEventListener("click",()=>{const dialog=b.closest("dialog");if(dialog===entryDialog&&(v11Saving||v11Booking||v11CorrectionRequest)){showErr(entryForm,"Confira a operação pendente antes de fechar. Se necessário, recarregue e confira a agenda antes de reenviar.");return;}dialog.close();}));
  $("#quick-add").hidden=true;
  const initialDate=$("#finance-date"); initialDate.value=state.date;
  // This only prompts the admin about unresolved days; the database cron closes eligible days independently.
  window.setInterval(()=>{if(state.session&&document.visibilityState!=="hidden")checkPendingClosing();},60000);
  restoreSession();
  if ("serviceWorker" in navigator) window.addEventListener("load", () => { navigator.serviceWorker.register("./sw.js", { scope: "./" }).catch(() => {}); });
})();
