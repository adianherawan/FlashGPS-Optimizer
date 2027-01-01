(function () {
  "use strict";

  const MOD_ID = window.OPT_MOD_ID || "flashgps_gps_optimize";
  const CTL = "/data/adb/modules/" + MOD_ID + "/scripts/net_tweak_ctl.sh";
  const BENCH_CTL = "/data/adb/modules/" + MOD_ID + "/scripts/net_benchmark.sh";
  const $ = function (id) { return document.getElementById(id); };

  const elBanner = $("banner");
  const elMeta = $("meta");
  const elOut = $("output");
  const elFeatList = $("features-list");
  const elProfileCurrent = $("profile-current");
  const elProfileHint = $("profile-hint");
  const elVerify = $("verify-status");
  const elRecommendation = $("monitor-recommendation");

  const toggleMap = {
    NET_BBR: $("tg-bbr"),
    NET_TCP_LATENCY: $("tg-latency"),
    NET_KEEPALIVE: $("tg-keepalive"),
    NET_WMEM_FLOOR: $("tg-wmem")
  };

  const profiles = {
    balanced: "BBR + TCP LATENCY tanpa Keepalive dan WMEM Floor.",
    stock: "Parameter jaringan dikembalikan ke backup kernel perangkat.",
    persistent: "Balanced dengan TCP Keepalive 180 detik untuk socket idle yang mendukung SO_KEEPALIVE.",
    experimental: "Belum tersedia sampai kandidat diuji dan divalidasi."
  };
  let busy = false;
  let selectedProfile = null;

  function showError(msg) {
    elBanner.textContent = msg;
    elBanner.classList.add("show");
  }

  function clearError() {
    elBanner.textContent = "";
    elBanner.classList.remove("show");
  }

  function escHtml(str) {
    return String(str).replace(/&/g, "&amp;").replace(/</g, "&lt;")
      .replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");
  }

  function ksuExec(cmd) {
    return new Promise(function (resolve, reject) {
      if (typeof window.ksu === "undefined" || typeof window.ksu.exec !== "function") {
        reject(new Error("WebUI harus dijalankan dari dalam KernelSU Manager."));
        return;
      }
      const cb = "ksu_cb_" + Date.now() + "_" + Math.floor(Math.random() * 100000);
      window[cb] = function (errno, stdout, stderr) {
        try { delete window[cb]; } catch (_) { window[cb] = undefined; }
        resolve({ errno: Number(errno), stdout: String(stdout || ""), stderr: String(stderr || "") });
      };
      try { window.ksu.exec(cmd, "{}", cb); }
      catch (err) { delete window[cb]; reject(err); }
    });
  }

  function setBusy(flag) {
    busy = flag;
    Object.keys(toggleMap).forEach(function (key) {
      if (toggleMap[key]) toggleMap[key].disabled = flag;
    });
    document.querySelectorAll("[data-ka-val], .btn, .feat-toggle, .profile-option:not(:disabled)")
      .forEach(function (el) { el.disabled = flag; });
    updateProfileControls();
    syncKaDisabled();
  }

  function updateProfileControls() {
    document.querySelectorAll("[data-profile]").forEach(function (btn) {
      const id = btn.getAttribute("data-profile");
      btn.classList.toggle("selected", id === selectedProfile);
      btn.classList.toggle("active", id === window.__flashGpsActiveProfile);
      if (id === "experimental") btn.disabled = true;
      else btn.disabled = busy;
    });
    $("btn-apply-profile").disabled = busy || !selectedProfile || selectedProfile === "experimental";
    $("btn-verify").disabled = busy;
    $("btn-restore-stock").disabled = busy;
    $("btn-monitor").disabled = busy;
  }

  function renderStatus(data) {
    const live = data.live || {};
    const cfg = data.config || {};
    const profile = data.profile || {};
    const verification = data.verification || {};

    elMeta.textContent = "ID: " + (data.mod_id || MOD_ID) +
      " | Kernel build: " + (data.kernel_build || "-") +
      " | uname: " + (data.kernel_release || data.kernel || "-");

    $("m-cc").textContent = (live.cc || "-") + " / " + (live.qdisc || "-");
    $("m-route").textContent = live.route_dev || "-";
    $("m-sockets").textContent = "BBR " + (live.bbr_sockets || 0) +
      " · BBR3 " + (live.bbr3_sockets || 0) +
      " · CUBIC " + (live.cubic_sockets || 0) +
      " · Reno " + (live.reno_sockets || 0);
    $("m-ka").textContent = (live.keepalive_time || "-") + " dtk";
    $("m-wmem").textContent = live.tcp_wmem || "-";

    Object.keys(toggleMap).forEach(function (key) {
      if (toggleMap[key]) toggleMap[key].checked = Number(cfg[key]) === 1;
    });

    const kaEnabled = Number(cfg.NET_KEEPALIVE) === 1;
    const kaTime = Number(cfg.NET_KEEPALIVE_TIME) || 180;
    document.querySelectorAll("[data-ka-val]").forEach(function (btn) {
      const value = Number(btn.getAttribute("data-ka-val"));
      btn.classList.toggle("active", value === kaTime);
      btn.disabled = busy || !kaEnabled;
    });

    const activeId = profile.id || "custom";
    window.__flashGpsActiveProfile = activeId;
    if (["balanced", "stock", "persistent"].indexOf(activeId) >= 0) selectedProfile = activeId;
    else selectedProfile = null;
    elProfileCurrent.textContent = "Profil konfigurasi: " + (profile.label || "Kustom") +
      (Number(verification.ok) === 1 ? " · Terverifikasi" : " · Perlu verifikasi");
    elVerify.textContent = Number(verification.ok) === 1
      ? "✓ " + (verification.details || "Parameter sesuai.")
      : "! " + (verification.details || "Ada parameter yang belum sesuai.");
    elVerify.classList.toggle("verify-ok", Number(verification.ok) === 1);
    elVerify.classList.toggle("verify-fail", Number(verification.ok) !== 1);
    elProfileHint.textContent = selectedProfile
      ? profiles[selectedProfile]
      : "Konfigurasi saat ini merupakan kombinasi Kustom. Pilih profil untuk menerapkannya.";
    updateProfileControls();

    const feats = Array.isArray(data.features) ? data.features : [];
    if (!feats.length) {
      elFeatList.innerHTML = '<p class="empty-note">Belum ada fitur tambahan terdaftar. Tambahkan baris di <code>scripts/features.conf</code>.</p>';
      return;
    }
    elFeatList.innerHTML = feats.map(function (feat) {
      const checked = Number(feat.enabled) === 1 ? " checked" : "";
      return '<div class="row"><div class="row-info"><div class="row-title">' +
        escHtml(feat.title || feat.key) + '</div><div class="row-desc">' +
        escHtml(feat.desc || "") + '</div></div><label class="switch"><input class="feat-toggle" type="checkbox" data-feat-key="' +
        escHtml(feat.key) + '"' + checked + '><span class="slider"></span></label></div>';
    }).join("");
    document.querySelectorAll(".feat-toggle").forEach(function (input) {
      input.addEventListener("change", function () {
        runSet(input.getAttribute("data-feat-key"), input.checked ? "1" : "0");
      });
    });
  }

  async function callCtlJson(args, ctlPath) {
    const target = ctlPath || CTL;
    const res = await ksuExec("sh " + target + " " + args);
    const raw = String(res.stdout || "").trim();
    let data = null;
    if (raw) {
      try { data = JSON.parse(raw); }
      catch (_) {
        if (res.errno !== 0) throw new Error(res.stderr || raw || "Perintah gagal (errno " + res.errno + ")");
        throw new Error("Respons backend bukan JSON yang valid: " + raw.slice(0, 180));
      }
    }
    if (res.errno !== 0) throw new Error((data && data.error) || res.stderr || raw || "Perintah gagal (errno " + res.errno + ")");
    if (!data || typeof data !== "object") throw new Error("Backend tidak mengembalikan data JSON.");
    if (data.error) throw new Error(data.error);
    return data;
  }

  async function refresh() {
    if (busy) return;
    setBusy(true); clearError();
    try { renderStatus(await callCtlJson("status")); }
    catch (err) { showError(err.message); }
    finally { setBusy(false); }
  }

  function syncKaDisabled() {
    const enabled = toggleMap.NET_KEEPALIVE && toggleMap.NET_KEEPALIVE.checked;
    document.querySelectorAll("[data-ka-val]").forEach(function (btn) {
      btn.disabled = busy || !enabled;
    });
  }

  async function runSet(key, value) {
    if (!/^[A-Z0-9_]+$/.test(key) || !/^[0-9]+$/.test(String(value))) {
      showError("Parameter tidak valid."); return;
    }
    setBusy(true); clearError();
    try {
      const data = await callCtlJson("set " + key + " " + value);
      renderStatus(data);
      elOut.textContent = "[OK] " + key + " = " + value + " diterapkan.";
    } catch (err) {
      showError(err.message);
      try { renderStatus(await callCtlJson("status")); } catch (_) {}
    } finally { setBusy(false); }
  }

  async function applySelectedProfile() {
    if (!selectedProfile || selectedProfile === "experimental") return;
    const id = selectedProfile;
    setBusy(true); clearError();
    elOut.textContent = "Menerapkan profil " + id + "...";
    try {
      const data = await callCtlJson("profile " + id);
      renderStatus(data);
      elOut.textContent = "[OK] Profil " + (data.profile && data.profile.label ? data.profile.label : id) +
        " diterapkan. " + ((data.verification && Number(data.verification.ok) === 1)
          ? "Verifikasi berhasil." : "Periksa hasil verifikasi pada panel.");
    } catch (err) { showError(err.message); }
    finally { setBusy(false); }
  }

  async function verifySettings() {
    setBusy(true); clearError();
    try {
      const data = await callCtlJson("verify");
      renderStatus(data);
      elOut.textContent = Number((data.verification || {}).ok) === 1
        ? "[OK] Semua parameter sesuai konfigurasi."
        : "[WARN] " + ((data.verification || {}).details || "Ada parameter yang belum sesuai.");
    } catch (err) { showError(err.message); }
    finally { setBusy(false); }
  }

  async function restoreStock() {
    if (!window.confirm("Pulihkan parameter jaringan ke nilai backup kernel perangkat? Fitur GPS tidak diubah.")) return;
    selectedProfile = "stock";
    await applySelectedProfile();
  }

  async function runMonitor() {
    setBusy(true); clearError();
    elOut.textContent = "Mengukur ping dan trafik interface (sekitar 7–10 detik)...";
    try {
      const data = await callCtlJson("monitor");
      $("mon-idle").textContent = data.idle_avg_ms === "-" ? "Tidak tersedia" : data.idle_avg_ms + " ms";
      $("mon-loaded").textContent = "Belum diuji";
      $("mon-jitter").textContent = data.jitter_ms === "-" ? "-" : data.jitter_ms + " ms";
      $("mon-loss").textContent = data.packet_loss_pct + "%";
      $("mon-rx").textContent = data.rx_mbps + " Mbps";
      $("mon-tx").textContent = data.tx_mbps + " Mbps";
      $("mon-retrans").textContent = data.tcp_retrans_total + " / " + data.tcp_out_total;
      $("loaded-note").textContent = data.loaded_note || "Loaded latency belum diukur.";
      elRecommendation.textContent = "Interface: " + (data.route_dev || "-") + " · " + (data.recommendation || "");
      elOut.textContent = "[MONITOR] Target " + data.target + " via " + data.route_dev +
        "\nIdle avg: " + data.idle_avg_ms + " ms | Jitter: " + data.jitter_ms +
        " ms | Loss: " + data.packet_loss_pct + "%\nInterface RX/TX: " + data.rx_mbps + "/" +
        data.tx_mbps + " Mbps (sampel 2 detik)\nTCP retrans/out sejak boot: " +
        data.tcp_retrans_total + "/" + data.tcp_out_total +
        "\nLoaded latency: tidak diukur oleh monitor pasif.";
    } catch (err) { showError(err.message); }
    finally { setBusy(false); }
  }

  async function runPing() {
    setBusy(true); clearError();
    elOut.textContent = "Menjalankan ping 1.1.1.1 (4 paket)...";
    try {
      const res = await ksuExec("sh " + CTL + " ping");
      elOut.textContent = (res.stdout || res.stderr || "Tidak ada output.").trim();
    } catch (err) { showError(err.message); }
    finally { setBusy(false); }
  }

  Object.keys(toggleMap).forEach(function (key) {
    if (toggleMap[key]) toggleMap[key].addEventListener("change", function () {
      runSet(key, toggleMap[key].checked ? "1" : "0");
    });
  });
  document.querySelectorAll("[data-ka-val]").forEach(function (btn) {
    btn.addEventListener("click", function () { runSet("NET_KEEPALIVE_TIME", btn.getAttribute("data-ka-val")); });
  });
  document.querySelectorAll("[data-profile]").forEach(function (btn) {
    btn.addEventListener("click", function () {
      const id = btn.getAttribute("data-profile");
      if (id === "experimental" || btn.disabled) return;
      selectedProfile = id;
      elProfileHint.textContent = profiles[id];
      updateProfileControls();
    });
  });

  $("btn-refresh").addEventListener("click", refresh);
  $("btn-apply-profile").addEventListener("click", applySelectedProfile);
  $("btn-verify").addEventListener("click", verifySettings);
  $("btn-restore-stock").addEventListener("click", restoreStock);
  $("btn-monitor").addEventListener("click", runMonitor);
  $("btn-ping").addEventListener("click", runPing);

  // ─── Full Network Diagnostics (v1.4) ───
  const diagState = {
    activeTab: "quick",
    pollTimer: null,
    pollCount: 0,
    sawRunning: false,
    lastProgress: null,
    historyCache: null
  };

  function setDiagTab(name) {
    diagState.activeTab = name;
    document.querySelectorAll(".diag-tab").forEach(function (t) {
      t.classList.toggle("active", t.getAttribute("data-tab") === name);
    });
    document.querySelectorAll(".diag-panel").forEach(function (p) {
      p.classList.toggle("active", p.getAttribute("data-panel") === name);
    });
    if (name === "history") loadHistory();
    if (name === "recommend") loadRecommendation();
    if (name === "compare") loadCompareOptions();
    if (name === "apply") loadApplyOptions();
    if (name === "restore") loadRestoreInfo();
  }

  function updateProgressUI(prog) {
    const wrap = $("diag-progress");
    if (!prog || !prog.progress) { wrap.hidden = true; return; }
    wrap.hidden = false;
    const p = prog.progress;
    const chip = $("diag-progress-state");
    chip.textContent = p.state || "-";
    chip.className = "diag-prog-chip state-" + (p.state || "");
    const cand = (p.candidate && p.candidate !== "-") ? p.candidate : "(idle)";
    $("diag-progress-candidate").textContent = cand;
    $("diag-progress-step").textContent = (p.step || 0) + "/" + (p.total || 0);
    const pct = (p.total > 0) ? Math.min(100, p.step / p.total * 100) : 0;
    $("diag-progress-fill").style.width = pct + "%";
    $("diag-progress-detail").textContent = p.detail || "-";
  }

  function setCancelButtons(active) {
    ["btn-quick-cancel", "btn-full-cancel", "btn-individual-cancel"].forEach(function (id) {
      const el = $(id); if (el) el.disabled = !active;
    });
    ["btn-quick-start", "btn-full-start", "btn-individual-start"].forEach(function (id) {
      const el = $(id); if (el) el.disabled = active;
    });
  }

  function stopPolling() {
    if (diagState.pollTimer) {
      clearInterval(diagState.pollTimer);
      diagState.pollTimer = null;
    }
  }

  async function pollOnce() {
    try {
      const prog = await callCtlJson("progress", BENCH_CTL);
      diagState.lastProgress = prog;
      updateProgressUI(prog);
      const running = prog.lock === "locked";
      if (running) diagState.sawRunning = true;
      setCancelButtons(running);
      diagState.pollCount++;
      const grace = diagState.pollCount <= 2;
      if (!running && !grace) {
        stopPolling();
        const st = prog.progress ? prog.progress.state : "";
        if (st === "complete" && prog.session) {
          await loadSessionInto(prog.session, diagState.activeTab);
        } else if (st === "cancelled" || st === "aborted" || st === "failed" || st === "restore_failed") {
          const rid = diagState.activeTab === "quick" ? "quick-result" : (diagState.activeTab === "full" ? "full-result" : "individual-result");
          const el = $(rid);
          if (el) el.innerHTML = '<span class="diag-warn">Sesi berhenti: ' + escHtml(st) + (st === "cancelled" ? " (dibatalkan)" : "") + '. Snapshot dipulihkan.</span>';
        }
      }
    } catch (err) {
      stopPolling();
    }
  }

  function startPolling() {
    stopPolling();
    diagState.pollCount = 0;
    diagState.sawRunning = false;
    pollOnce();
    diagState.pollTimer = setInterval(pollOnce, 2000);
  }

  async function launchBench(mode, args) {
    clearError();
    const resultId = mode === "quick" ? "quick-result" : (mode === "full" ? "full-result" : "individual-result");
    $(resultId).innerHTML = "<span>Memulai benchmark...</span>";
    try {
      const res = await callCtlJson("launch " + mode + (args ? " " + args : ""), BENCH_CTL);
      if (res && res.launched) {
        startPolling();
      } else {
        $(resultId).innerHTML = '<span class="diag-warn">launch tidak mengembalikan status</span>';
      }
    } catch (err) {
      $(resultId).innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
    }
  }

  async function cancelBench() {
    try {
      await callCtlJson("cancel", BENCH_CTL);
      pollOnce();
    } catch (err) {
      showError(err.message);
    }
  }

  async function loadHistory() {
    try {
      const data = await callCtlJson("history", BENCH_CTL);
      diagState.historyCache = data.sessions || [];
      renderHistoryList(diagState.historyCache);
    } catch (err) {
      $("history-result").innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
    }
  }

  function renderHistoryList(sessions) {
    const el = $("history-result");
    if (!sessions || !sessions.length) {
      el.innerHTML = '<p class="empty-note">Belum ada sesi benchmark.</p>';
      return;
    }
    el.innerHTML = sessions.map(function (s) {
      const path = escHtml(s.path);
      const cand = s.candidate || "(tidak ada)";
      const score = Number(s.score || 0).toFixed(2);
      const mode = escHtml(s.mode || "-");
      return '<div class="diag-session-item" data-session="' + path + '">' +
        '<div class="s-line"><span class="s-mode ' + mode + '">' + mode + '</span>' +
        '<span class="s-time">' + escHtml(s.started_at || "") + '</span></div>' +
        '<div class="s-line"><b>' + escHtml(cand) + '</b> · score ' + score + ' · ' + escHtml(s.confidence || "-") + '</div>' +
        '</div>';
    }).join("");
    el.querySelectorAll(".diag-session-item").forEach(function (item) {
      item.addEventListener("click", function () {
        showSessionDetail(item.getAttribute("data-session"));
      });
    });
  }

  async function showSessionDetail(sessionPath) {
    const el = $("history-result");
    el.innerHTML = "<span>Memuat sesi...</span>";
    try {
      const data = await callCtlJson("session " + sessionPath, BENCH_CTL);
      renderSessionDetail(data);
    } catch (err) {
      el.innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
    }
  }

  function renderSessionDetail(data) {
    const el = $("history-result");
    const rec = data.recommendation || {};
    let html = '<div class="diag-row"><div class="diag-k">Mode</div><div class="diag-v">' + escHtml(data.mode || "-") + '</div></div>';
    html += '<div class="diag-row"><div class="diag-k">Repeats</div><div class="diag-v">' + escHtml(data.repeats || "-") + '</div></div>';
    html += '<div class="diag-row"><div class="diag-k">State</div><div class="diag-v">' + escHtml(data.state || "-") + '</div></div>';
    html += '<div class="diag-row"><div class="diag-k">Restore</div><div class="diag-v">' + escHtml(data.restore_status || "-") + '</div></div>';
    if (rec.candidate) {
      html += '<div class="diag-row"><div class="diag-k">Rekomendasi</div><div class="diag-v">' + escHtml(rec.candidate) +
        " (score " + Number(rec.score || 0).toFixed(2) + ", " + escHtml(rec.confidence || "-") + ")</div></div>";
    }
    if (rec.categories) {
      const cats = rec.categories;
      html += '<div class="diag-row"><div class="diag-k">Best Throughput</div><div class="diag-v">' + escHtml(cats.best_throughput ? cats.best_throughput.candidate : "-") + '</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Best Responsiveness</div><div class="diag-v">' + escHtml(cats.best_responsiveness ? cats.best_responsiveness.candidate : "-") + '</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Best Stability</div><div class="diag-v">' + escHtml(cats.best_stability ? cats.best_stability.candidate : "-") + '</div></div>';
    }
    if (data.summary && data.summary.length) {
      html += '<div style="margin-top:8px;font-weight:650;color:#e6edf3">Summary</div>';
      data.summary.forEach(function (c) {
        html += '<div class="diag-row"><div class="diag-k">' + escHtml(c.candidate) + " · " + escHtml(c.eligibility || "-") + '</div>' +
          '<div class="diag-v">' + Number(c.score || 0).toFixed(2) + " · " + Number(c.geomean || 0).toFixed(2) + " Mbps</div></div>";
      });
    }
    el.innerHTML = html;
  }

  async function loadSessionInto(sessionPath, tabName) {
    try {
      const data = await callCtlJson("session " + sessionPath, BENCH_CTL);
      const resultElId = tabName === "quick" ? "quick-result" : (tabName === "full" ? "full-result" : "individual-result");
      const el = $(resultElId);
      if (!el) return;
      const rec = data.recommendation || {};
      let html = '<div><span class="diag-ok">Sesi selesai</span> · ' + escHtml(sessionPath.split("/").pop()) + '</div>';
      if (rec.candidate) {
        html += '<div class="diag-row"><div class="diag-k">Rekomendasi</div><div class="diag-v">' + escHtml(rec.candidate) +
          " (" + escHtml(rec.confidence || "-") + ")</div></div>";
      } else {
        html += '<div class="diag-row"><div class="diag-k">Rekomendasi</div><div class="diag-v diag-warn">tidak ada</div></div>';
      }
      el.innerHTML = html;
    } catch (err) { /* ignore */ }
  }

  async function loadRecommendation() {
    try {
      const hist = await callCtlJson("history", BENCH_CTL);
      const sessions = hist.sessions || [];
      if (!sessions.length) {
        $("recommend-result").innerHTML = '<span class="diag-warn">Belum ada sesi.</span>';
        return;
      }
      const latest = sessions[0];
      const data = await callCtlJson("session " + latest.path, BENCH_CTL);
      const rec = data.recommendation || {};
      const el = $("recommend-result");
      if (!rec.candidate) {
        el.innerHTML = '<span class="diag-warn">Sesi terakhir tidak menghasilkan rekomendasi.</span>';
        return;
      }
      let html = '<div class="diag-row"><div class="diag-k">Sesi</div><div class="diag-v">' + escHtml(latest.path.split("/").pop()) + " (" + escHtml(latest.mode) + ')</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Candidate</div><div class="diag-v">' + escHtml(rec.candidate) + '</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Score</div><div class="diag-v">' + Number(rec.score || 0).toFixed(2) + '</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Confidence</div><div class="diag-v">' + escHtml(rec.confidence || "-") + '</div></div>';
      if (rec.confidence === "low" || rec.confidence === "none") {
        html += '<div class="diag-row"><div class="diag-k diag-warn">Peringatan</div><div class="diag-v diag-warn">Confidence rendah — tinjau sebelum apply.</div></div>';
      }
      if (rec.categories) {
        const cats = rec.categories;
        if (cats.best_throughput) html += '<div class="diag-row"><div class="diag-k">Best Throughput</div><div class="diag-v">' + escHtml(cats.best_throughput.candidate) + " (" + Number(cats.best_throughput.geomean_mbps || 0).toFixed(2) + ' Mbps)</div></div>';
        if (cats.best_responsiveness) html += '<div class="diag-row"><div class="diag-k">Best Responsiveness</div><div class="diag-v">' + escHtml(cats.best_responsiveness.candidate) + " (" + Number(cats.best_responsiveness.loaded_avg_ms || 0).toFixed(2) + ' ms)</div></div>';
        if (cats.best_stability) html += '<div class="diag-row"><div class="diag-k">Best Stability</div><div class="diag-v">' + escHtml(cats.best_stability.candidate) + " (CV " + Number(cats.best_stability.cv_avg_pct || 0).toFixed(2) + '%)</div></div>';
      }
      el.innerHTML = html;
    } catch (err) {
      $("recommend-result").innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
    }
  }

  async function loadCompareOptions() {
    try {
      const hist = await callCtlJson("history", BENCH_CTL);
      const sessions = hist.sessions || [];
      const a = $("compare-a"), b = $("compare-b");
      const curA = a.value, curB = b.value;
      const opts = '<option value="">- pilih sesi -</option>' + sessions.map(function (s) {
        return '<option value="' + escHtml(s.path) + '">' + escHtml((s.started_at || "") + " · " + (s.mode || "-") + " · " + (s.candidate || "-")) + '</option>';
      }).join("");
      a.innerHTML = opts; b.innerHTML = opts;
      if (curA) a.value = curA;
      if (curB) b.value = curB;
    } catch (err) { /* ignore */ }
  }

  async function runCompare() {
    const a = $("compare-a").value, b = $("compare-b").value;
    if (!a || !b) { $("compare-result").innerHTML = '<span class="diag-warn">Pilih dua sesi.</span>'; return; }
    try {
      const pair = await Promise.all([
        callCtlJson("session " + a, BENCH_CTL),
        callCtlJson("session " + b, BENCH_CTL)
      ]);
      const da = pair[0], db = pair[1];
      const mapA = {}, mapB = {};
      (da.summary || []).forEach(function (c) { mapA[c.candidate] = c; });
      (db.summary || []).forEach(function (c) { mapB[c.candidate] = c; });
      const all = {};
      Object.keys(mapA).forEach(function (k) { all[k] = 1; });
      Object.keys(mapB).forEach(function (k) { all[k] = 1; });
      const keys = Object.keys(all);
      if (!keys.length) { $("compare-result").innerHTML = '<span class="diag-warn">Sesi tidak memiliki summary.</span>'; return; }
      let html = '<div class="diag-row"><div class="diag-k">Kandidat</div><div class="diag-v">A score / B score</div></div>';
      keys.forEach(function (c) {
        const a1 = mapA[c], b1 = mapB[c];
        html += '<div class="diag-row"><div class="diag-k">' + escHtml(c) + '</div><div class="diag-v">' +
          (a1 ? Number(a1.score || 0).toFixed(2) : "-") + " / " + (b1 ? Number(b1.score || 0).toFixed(2) : "-") + '</div></div>';
      });
      $("compare-result").innerHTML = html;
    } catch (err) {
      $("compare-result").innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
    }
  }

  async function loadApplyOptions() {
    try {
      const hist = await callCtlJson("history", BENCH_CTL);
      const sessions = (hist.sessions || []).filter(function (s) { return s.candidate; });
      const sel = $("apply-session");
      const cur = sel.value;
      sel.innerHTML = '<option value="">- pilih sesi dengan rekomendasi -</option>' + sessions.map(function (s) {
        return '<option value="' + escHtml(s.path) + '">' + escHtml((s.started_at || "") + " · " + (s.mode || "-") + " · " + s.candidate + " (" + s.confidence + ")") + '</option>';
      }).join("");
      if (cur) sel.value = cur;
    } catch (err) { /* ignore */ }
  }

  async function runApplyRecommended() {
    const sessionPath = $("apply-session").value;
    if (!sessionPath) { $("apply-result").innerHTML = '<span class="diag-warn">Pilih sesi.</span>'; return; }
    try {
      const sessData = await callCtlJson("session " + sessionPath, BENCH_CTL);
      const rec = sessData.recommendation || {};
      if (!rec.candidate) { $("apply-result").innerHTML = '<span class="diag-warn">Sesi tidak punya rekomendasi.</span>'; return; }
      const msg = "Terapkan " + rec.candidate + " (score " + Number(rec.score || 0).toFixed(2) + ", confidence " + rec.confidence + ")?\n\nSnapshot akan dibuat sebelum apply. GPS tidak disentuh.";
      if (!window.confirm(msg)) return;
      setBusy(true);
      $("apply-result").innerHTML = "<span>Menerapkan...</span>";
      const res = await callCtlJson("apply-recommended " + sessionPath);
      if (res.ok === 1) {
        $("apply-result").innerHTML = '<span class="diag-ok">Diterapkan: ' + escHtml(res.applied_candidate) + '</span>' +
          '<div class="diag-row"><div class="diag-k">Profile</div><div class="diag-v">' + escHtml(res.current_profile_label) + '</div></div>' +
          '<div class="diag-row"><div class="diag-k">Verifikasi</div><div class="diag-v diag-ok">OK</div></div>';
        await refresh();
      } else {
        $("apply-result").innerHTML = '<span class="diag-warn">' + escHtml(res.error || "gagal") + '</span>';
      }
      setBusy(false);
    } catch (err) {
      $("apply-result").innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
      setBusy(false);
    }
  }

  async function loadRestoreInfo() {
    try {
      const data = await callCtlJson("status");
      const el = $("restore-info");
      if (Number(data.snapshot_available) === 1) {
        el.innerHTML = "<span>Ada snapshot dari apply terakhir. Restore akan mengembalikan profil sebelumnya.</span>";
        $("btn-restore-start").disabled = false;
      } else {
        el.innerHTML = "<span>Tidak ada snapshot. Apply Recommended dulu, baru Restore bisa dipakai.</span>";
        $("btn-restore-start").disabled = true;
      }
    } catch (err) {
      $("restore-info").innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
    }
  }

  async function runRestorePrevious() {
    if (!window.confirm("Pulihkan profil dari sebelum apply terakhir? GPS tidak disentuh.")) return;
    setBusy(true);
    $("restore-result").innerHTML = "<span>Memulihkan...</span>";
    try {
      const res = await callCtlJson("restore-previous");
      if (res.ok === 1) {
        $("restore-result").innerHTML = '<span class="diag-ok">Dipulihkan ke: ' + escHtml(res.restored_profile_label) + '</span>';
        await refresh();
        await loadRestoreInfo();
      } else {
        $("restore-result").innerHTML = '<span class="diag-warn">' + escHtml(res.error || "gagal") + '</span>';
      }
    } catch (err) {
      $("restore-result").innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
    }
    setBusy(false);
  }

  function updateIndividualEstimate() {
    const cbs = document.querySelectorAll("#diag-individual-checks input[type=checkbox]:checked");
    const n = cbs.length;
    const rep = Number($("diag-individual-repeats").value) || 1;
    const est = n * rep * 8;
    $("diag-individual-estimate").textContent = "~" + est + " MiB";
  }

  async function runIndividualBench() {
    const cbs = document.querySelectorAll("#diag-individual-checks input[type=checkbox]:checked");
    const list = Array.from(cbs).map(function (c) { return c.value; }).join(",");
    const rep = Number($("diag-individual-repeats").value) || 3;
    if (!list) { $("individual-result").innerHTML = '<span class="diag-warn">Pilih minimal satu kandidat.</span>'; return; }
    if (rep < 1 || rep > 10) { $("individual-result").innerHTML = '<span class="diag-warn">Repeats harus 1-10.</span>'; return; }
    const est = cbs.length * rep * 8;
    if (!window.confirm("Jalankan " + cbs.length + " kandidat × " + rep + " repeats (~" + est + " MiB)?")) return;
    $("individual-result").innerHTML = "";
    await launchBench("diag", list + " " + rep);
  }

  async function runHealthCheck() {
    $("health-result").innerHTML = "<span>Mengukur ~7 detik...</span>";
    setBusy(true);
    try {
      const data = await callCtlJson("monitor");
      let html = '<div class="diag-row"><div class="diag-k">Interface</div><div class="diag-v">' + escHtml(data.route_dev || "-") + '</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Idle Latency</div><div class="diag-v">' + escHtml(data.idle_avg_ms) + ' ms</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Jitter</div><div class="diag-v">' + escHtml(data.jitter_ms) + ' ms</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Packet Loss</div><div class="diag-v">' + escHtml(data.packet_loss_pct) + ' %</div></div>';
      html += '<div class="diag-row"><div class="diag-k">RX/TX</div><div class="diag-v">' + escHtml(data.rx_mbps) + " / " + escHtml(data.tx_mbps) + ' Mbps</div></div>';
      html += '<div class="diag-row"><div class="diag-k">Rekomendasi</div><div class="diag-v">' + escHtml(data.recommendation || "-") + '</div></div>';
      $("health-result").innerHTML = html;
    } catch (err) {
      $("health-result").innerHTML = '<span class="diag-warn">' + escHtml(err.message) + "</span>";
    }
    setBusy(false);
  }

  function initDiagnostics() {
    document.querySelectorAll(".diag-tab").forEach(function (t) {
      t.addEventListener("click", function () { setDiagTab(t.getAttribute("data-tab")); });
    });
    $("btn-quick-start").addEventListener("click", function () { launchBench("quick", ""); });
    $("btn-quick-cancel").addEventListener("click", cancelBench);
    $("btn-full-start").addEventListener("click", function () {
      if (!window.confirm("Full benchmark memakai ~624 MiB data. Lanjutkan?")) return;
      launchBench("full", "confirm-data");
    });
    $("btn-full-cancel").addEventListener("click", cancelBench);
    document.querySelectorAll("#diag-individual-checks input[type=checkbox]").forEach(function (c) {
      c.addEventListener("change", updateIndividualEstimate);
    });
    $("diag-individual-repeats").addEventListener("input", updateIndividualEstimate);
    $("btn-individual-start").addEventListener("click", runIndividualBench);
    $("btn-individual-cancel").addEventListener("click", cancelBench);
    updateIndividualEstimate();
    $("compare-a").addEventListener("change", runCompare);
    $("compare-b").addEventListener("change", runCompare);
    $("btn-health-start").addEventListener("click", runHealthCheck);
    $("btn-recommend-refresh").addEventListener("click", loadRecommendation);
    $("btn-apply-start").addEventListener("click", runApplyRecommended);
    $("btn-restore-start").addEventListener("click", runRestorePrevious);
    $("btn-history-refresh").addEventListener("click", loadHistory);
    setCancelButtons(false);

    pollOnce().then(function () {
      const lp = diagState.lastProgress;
      if (lp && lp.lock === "locked") {
        startPolling();
      }
    }).catch(function () {});
  }

  refresh();
  initDiagnostics();

  // ─── Update Notification (v1.5) ───
  let updateStatus = null;

  async function loadUpdateStatus() {
    try {
      const data = await callCtlJson("update-status");
      updateStatus = data;
      renderUpdateBanner(data);
      renderUpdateCard(data);
      return data;
    } catch (err) { return null; }
  }

  async function checkUpdate() {
    const btn = $("btn-update-check");
    if (btn) { btn.disabled = true; btn.textContent = "Mengecek..."; }
    try {
      await callCtlJson("update-check");
    } catch (err) {
      // status JSON sudah berisi error
    } finally {
      await loadUpdateStatus();
      if (btn) { btn.disabled = false; btn.textContent = "Cek Update"; }
    }
  }

  function renderUpdateBanner(data) {
    const banner = $("update-banner");
    const text = $("update-banner-text");
    if (!banner || !text) return;
    if (!data || !data.status || Number(data.status.has_update) !== 1) {
      banner.hidden = true; banner.classList.remove("show"); return;
    }
    if (data.dismissed && data.dismissed === data.status.latest) {
      banner.hidden = true; banner.classList.remove("show"); return;
    }
    text.textContent = "Update tersedia: " + (data.status.latest || "?") + " (terpasang " + (data.status.installed || "?") + ")";
    banner.hidden = false; banner.classList.add("show");
  }

  function renderUpdateCard(data) {
    const el = $("update-card-result");
    if (!el) return;
    if (!data || !data.status) {
      el.innerHTML = '<span class="diag-warn">Status update belum tersedia.</span>';
      return;
    }
    const s = data.status;
    let html = '';
    html += '<div class="diag-row"><div class="diag-k">Terpasang</div><div class="diag-v">' + escHtml(s.installed || "-") + '</div></div>';
    html += '<div class="diag-row"><div class="diag-k">Terbaru</div><div class="diag-v">' + escHtml(s.latest || "-") + '</div></div>';
    if (Number(s.has_update) === 1) {
      html += '<div class="diag-row"><div class="diag-k diag-ok">Status</div><div class="diag-v diag-ok">Update tersedia</div></div>';
      if (s.html_url) {
        html += '<div class="diag-row"><div class="diag-k">Rilis</div><div class="diag-v"><a href="' + escHtml(s.html_url) + '" target="_blank" rel="noopener">Buka halaman rilis</a></div></div>';
      }
    } else if (s.error) {
      html += '<div class="diag-row"><div class="diag-k diag-warn">Error</div><div class="diag-v diag-warn">' + escHtml(s.error) + '</div></div>';
    } else {
      html += '<div class="diag-row"><div class="diag-k">Status</div><div class="diag-v">Up to date</div></div>';
    }
    if (s.checked_at) {
      html += '<div class="diag-row"><div class="diag-k">Terakhir dicek</div><div class="diag-v">' + escHtml(s.checked_at) + '</div></div>';
    }
    el.innerHTML = html;
  }

  async function dismissUpdate() {
    if (!updateStatus || !updateStatus.status || !updateStatus.status.latest) return;
    const latest = updateStatus.status.latest;
    if (!/^v[0-9][0-9A-Za-z._-]*$/.test(latest)) { showError("Versi tidak valid"); return; }
    try {
      await callCtlJson("update-dismiss " + latest);
      await loadUpdateStatus();
    } catch (err) { showError(err.message); }
  }

  function isUpdateCheckStale(data) {
    if (!data || !data.status || !data.status.checked_at) return true;
    const checked = new Date(data.status.checked_at.replace(" ", "T"));
    if (isNaN(checked.getTime())) return true;
    return (Date.now() - checked.getTime()) > 86400000;
  }

  async function initUpdate() {
    $("btn-update-check").addEventListener("click", checkUpdate);
    $("btn-update-dismiss").addEventListener("click", dismissUpdate);
    $("btn-update-detail").addEventListener("click", function () {
      const card = $("card-update");
      if (card) card.scrollIntoView({ behavior: "smooth" });
    });
    const data = await loadUpdateStatus();
    if (isUpdateCheckStale(data)) {
      try {
        await callCtlJson("update-check");
        await loadUpdateStatus();
      } catch (e) { /* silent */ }
    }
  }

  initUpdate();
})();
