(() => {
  const state = {
    dates: [],
    selectedDate: null,
    report: null,
    tab: "amount", // "amount" | "pct" | "raw"
    currency: "ALL",
    query: "",
    loading: false,
  };

  const els = {
    dateMeta: document.getElementById("date-meta"),
    customDate: document.getElementById("custom-date"),
    datePills: document.getElementById("date-pills"),
    hkdCount: document.getElementById("hkd-count"),
    hkdTotal: document.getElementById("hkd-total"),
    hkdShares: document.getElementById("hkd-shares"),
    rmbCount: document.getElementById("rmb-count"),
    rmbTotal: document.getElementById("rmb-total"),
    rmbShares: document.getElementById("rmb-shares"),
    targetDateBadge: document.getElementById("target-date-badge"),
    recordCount: document.getElementById("record-count"),
    uniqueCodes: document.getElementById("unique-codes"),
    qaCard: document.getElementById("qa-card"),
    qaDot: document.getElementById("qa-dot"),
    qaStatus: document.getElementById("qa-status"),
    lateCount: document.getElementById("late-count"),
    searchInput: document.getElementById("search-input"),
    searchClear: document.getElementById("search-clear"),
    currencyChips: document.getElementById("currency-chips"),
    resultCount: document.getElementById("result-count"),
    listContainer: document.getElementById("list-container"),
    btnExportXlsx: document.getElementById("btn-export-xlsx"),
    btnExportXls: document.getElementById("btn-export-xls"),
    btnRefresh: document.getElementById("btn-refresh"),
    btnQa: document.getElementById("btn-qa"),
    btnTheme: document.getElementById("btn-theme"),
    detailSheet: document.getElementById("detail-sheet"),
    detailTitle: document.getElementById("detail-title"),
    detailTable: document.getElementById("detail-table"),
    detailClose: document.getElementById("detail-close"),
    qaSheet: document.getElementById("qa-sheet"),
    qaTable: document.getElementById("qa-table"),
    qaClose: document.getElementById("qa-close"),
    toast: document.getElementById("toast"),
  };

  let toastTimer = null;
  function showToast(msg) {
    els.toast.textContent = msg;
    els.toast.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => els.toast.classList.remove("show"), 2600);
  }

  function unitLabel(curr) {
    switch ((curr || "").toUpperCase()) {
      case "HKD": return "港元";
      case "RMB":
      case "CNY": return "元人民幣";
      case "USD": return "美元";
      case "GBP": return "英鎊";
      default: return curr || "";
    }
  }

  function formatCompactMoney(amount, curr) {
    if (amount == null || Number.isNaN(amount)) return "—";
    const unit = unitLabel(curr);
    if (amount >= 1e8) return `${(amount / 1e8).toFixed(2)} 億${unit}`;
    if (amount >= 1e4) return `${(amount / 1e4).toFixed(1)} 萬${unit}`;
    return `${Math.round(amount).toLocaleString("en-US")} ${unit}`;
  }

  function formatInt(n) {
    if (n == null || n === "") return "—";
    if (typeof n === "string") return n;
    return Math.round(n).toLocaleString("en-US");
  }

  function formatPrice(p) {
    if (p == null) return "—";
    return Number(p).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  }

  function formatPct(p) {
    if (p == null) return "未列明";
    return `${(p * 100).toFixed(4)}%`;
  }

  function currencyRank(curr) {
    const c = (curr || "").toUpperCase();
    if (c === "HKD") return 0;
    if (c === "RMB") return 1;
    return 2;
  }

  function escapeHtml(str) {
    return String(str ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function renderDatePills() {
    els.datePills.innerHTML = state.dates
      .map((d) => {
        const short = d.slice(5);
        const active = d === state.selectedDate ? "active" : "";
        return `<button class="date-pill tabular ${active}" data-date="${d}" type="button">${short}</button>`;
      })
      .join("");
  }

  function renderSummary() {
    const r = state.report;
    if (!r) return;
    els.dateMeta.innerHTML = `登載日 <strong>${r.publish_date}</strong> · 目標交易日 <strong>${r.target_trading_date}</strong>`;
    els.customDate.value = r.publish_date;

    const hkd = r.currency_totals?.HKD;
    els.hkdCount.textContent = hkd ? `${hkd.count} 筆` : "0 筆";
    els.hkdTotal.textContent = hkd ? formatCompactMoney(hkd.total_amount, "HKD") : "0 港元";
    els.hkdShares.textContent = hkd ? `${formatInt(hkd.total_shares)} 股` : "0 股";

    const rmb = r.currency_totals?.RMB;
    els.rmbCount.textContent = rmb ? `${rmb.count} 筆` : "0 筆";
    els.rmbTotal.textContent = rmb ? formatCompactMoney(rmb.total_amount, "RMB") : "0 元人民幣";
    els.rmbShares.textContent = rmb ? `${formatInt(rmb.total_shares)} 股` : "0 股";

    els.targetDateBadge.textContent = r.target_trading_date.slice(5);
    els.recordCount.textContent = `${r.target_count} 筆`;
    els.uniqueCodes.textContent = `唯一股號 ${r.target_unique_codes} 隻`;

    const hasWarn =
      r.qa.missing_zh_names > 0 ||
      r.qa.high_lt_low_errors > 0 ||
      r.qa.cancel_treasury_failed > 0 ||
      r.qa.pct_format_anomaly > 0 ||
      r.qa.vwap_exception_count > 0;
    els.qaDot.className = `qa-dot ${hasWarn ? "warn" : "ok"}`;
    els.qaStatus.textContent =
      r.qa.vwap_exception_count > 0
        ? `QA 例外 ${r.qa.vwap_exception_count} 筆`
        : "全部核對通過";
    els.lateCount.textContent = `補報 ${r.late_count} 筆 · 點按查看詳情`;

    // Rebuild currency chips dynamically if other currencies exist (e.g. GBP, USD)
    const currencies = Object.keys(r.currency_totals || {});
    const extra = currencies.filter((c) => c !== "HKD" && c !== "RMB");
    const chipDefs = [
      { key: "ALL", label: "全部" },
      { key: "HKD", label: "HKD 港元" },
      { key: "RMB", label: "RMB 人民幣" },
      ...extra.map((c) => ({ key: c, label: `${c} ${unitLabel(c)}` })),
    ];
    if (!chipDefs.some((x) => x.key === state.currency)) state.currency = "ALL";
    els.currencyChips.innerHTML = chipDefs
      .map(
        (c) =>
          `<button class="chip ${state.currency === c.key ? "active" : ""}" data-curr="${c.key}" type="button">${c.label}</button>`
      )
      .join("");
  }

  function getFilteredSortedRecords() {
    if (!state.report) return [];
    let list = [...state.report.records];

    if (state.currency !== "ALL") {
      list = list.filter((r) => r.currency === state.currency);
    }

    const q = state.query.trim().toLowerCase();
    if (q) {
      const stripped = q.replace(/^0+/, "");
      list = list.filter(
        (r) =>
          r.code.includes(q) ||
          (stripped && r.code.replace(/^0+/, "").includes(stripped)) ||
          r.name_zh.toLowerCase().includes(q) ||
          r.company_en.toLowerCase().includes(q)
      );
    }

    if (state.tab === "pct") {
      list.sort((a, b) => {
        const aNull = a.cumulative_pct == null ? 1 : 0;
        const bNull = b.cumulative_pct == null ? 1 : 0;
        if (aNull !== bNull) return aNull - bNull;
        if ((b.cumulative_pct ?? 0) !== (a.cumulative_pct ?? 0)) {
          return (b.cumulative_pct ?? 0) - (a.cumulative_pct ?? 0);
        }
        return a.code.localeCompare(b.code);
      });
    } else if (state.tab === "amount") {
      list.sort((a, b) => {
        const ra = currencyRank(a.currency);
        const rb = currencyRank(b.currency);
        if (ra !== rb) return ra - rb;
        if (a.currency !== b.currency) return a.currency.localeCompare(b.currency);
        if ((b.aggregate_price ?? 0) !== (a.aggregate_price ?? 0)) {
          return (b.aggregate_price ?? 0) - (a.aggregate_price ?? 0);
        }
        return a.code.localeCompare(b.code);
      });
    }
    return list;
  }

  function renderList() {
    const rows = getFilteredSortedRecords();
    els.resultCount.textContent = `${rows.length} 筆`;

    if (!rows.length) {
      els.listContainer.innerHTML = `<div class="status-box">找不到符合條件的回購紀錄。</div>`;
      return;
    }

    els.listContainer.innerHTML = rows
      .map((r, idx) => {
        const currClass = r.currency === "RMB" ? "rmb" : "";
        const priceRange =
          r.high_price === r.low_price
            ? formatPrice(r.high_price)
            : `${formatPrice(r.low_price)} – ${formatPrice(r.high_price)}`;
        const disposeText =
          r.for_cancellation > 0 && r.for_treasury > 0
            ? "註銷+庫存"
            : r.for_cancellation > 0
            ? "擬註銷"
            : r.for_treasury > 0
            ? "庫存股"
            : "未列明";

        return `
          <article class="stock-card" data-idx="${idx}">
            <div class="stock-top">
              <div class="stock-id">
                <div class="stock-name-line">
                  <span class="stock-code tabular">${escapeHtml(r.code)}</span>
                  <span class="stock-name">${escapeHtml(r.name_zh)}</span>
                </div>
                <div class="stock-sub">
                  <span class="tag-pill ${currClass}">${escapeHtml(r.currency)}</span>
                  <span class="tag-pill">${escapeHtml(r.sec_type)}</span>
                  <span>${disposeText}</span>
                </div>
              </div>
              <div class="stock-right">
                <div class="stock-amount tabular">${formatCompactMoney(r.aggregate_price, r.currency)}</div>
                <div class="stock-pct tabular">累計 ${formatPct(r.cumulative_pct)}</div>
              </div>
            </div>
            <div class="stock-metrics">
              <div class="metric-item">
                <span class="metric-k">回購股數</span>
                <span class="metric-v tabular">${formatInt(r.shares)} 股</span>
              </div>
              <div class="metric-item">
                <span class="metric-k">價格區間</span>
                <span class="metric-v tabular">${priceRange}</span>
              </div>
              <div class="metric-item">
                <span class="metric-k">原幣總代價</span>
                <span class="metric-v tabular">${formatInt(r.aggregate_price)}</span>
              </div>
            </div>
          </article>
        `;
      })
      .join("");

    els.listContainer.querySelectorAll(".stock-card").forEach((card) => {
      card.addEventListener("click", () => {
        const item = rows[Number(card.dataset.idx)];
        if (item) openDetailSheet(item);
      });
    });
  }

  function openDetailSheet(rec) {
    const unit = unitLabel(rec.currency);
    els.detailTitle.textContent = `${rec.code} ${rec.name_zh}`;
    const pairs = [
      ["五位文字股號", rec.code],
      ["官方核實繁體中文名稱", rec.name_zh],
      ["官方英文名稱", rec.company_en],
      ["交易日期", rec.trading_date],
      ["證券類別", rec.sec_type],
      ["累計回購佔授權決議日股本比例", formatPct(rec.cumulative_pct)],
      ["回購總代價原幣（畫面整數）", `${formatInt(rec.aggregate_price)} ${unit}`],
      ["回購股數", `${formatInt(rec.shares)} 股`],
      ["最高價", `${formatPrice(rec.high_price)} ${unit}`],
      ["最低價", `${formatPrice(rec.low_price)} ${unit}`],
      ["推算均價 (VWAP)", rec.vwap != null ? `${rec.vwap.toFixed(4)} ${unit}` : "—"],
      ["幣種", rec.currency],
      ["回購方式", rec.method],
      ["擬註銷股數", formatInt(rec.for_cancellation)],
      ["庫存股數", formatInt(rec.for_treasury)],
      ["授權下累計回購股數", formatInt(rec.cumulative_shares)],
    ];
    els.detailTable.innerHTML = pairs
      .map(([k, v]) => `<tr><td>${escapeHtml(k)}</td><td class="tabular">${escapeHtml(v)}</td></tr>`)
      .join("");
    els.detailSheet.classList.add("open");
    els.detailSheet.setAttribute("aria-hidden", "false");
  }

  function openQaSheet() {
    const r = state.report;
    if (!r) return;
    const rows = [
      ["官方來源", `<a href="${escapeHtml(r.source_url)}" target="_blank" rel="noopener" style="color:var(--navy)">開啟 HKEX 原始連結</a>`],
      ["登載日", r.publish_date],
      ["目標交易日", r.target_trading_date],
      ["匯出中文檔名", r.xlsx_filename],
      ["官方原始檔大小", `${formatInt(r.file_size_bytes)} bytes`],
      ["SHA256", r.sha256.slice(0, 20) + "…"],
      ["官方全部資料列", `${r.total_official_rows} 筆`],
      ["目標交易日紀錄", `${r.target_count} 筆（唯一股號 ${r.target_unique_codes} 隻）`],
      ["補報紀錄", `${r.late_count} 筆（完整保留於「官方原始欄位」）`],
      ["日期分布", JSON.stringify(r.date_distribution)],
      ["繁中名稱缺口", `${r.qa.missing_zh_names} 筆`],
      ["最高價 ≥ 最低價異常", `${r.qa.high_lt_low_errors} 筆`],
      ["VWAP 範圍例外", `${r.qa.vwap_exception_count} 筆`],
      ["VWAP 例外說明", r.qa.vwap_exception_notes],
      ["註銷＋庫存核對失敗", `${r.qa.cancel_treasury_failed} 筆（可核對 ${r.qa.cancel_treasury_checkable} / 空白 ${r.qa.cancel_treasury_blank}）`],
      ["百分比格式異常", `${r.qa.pct_format_anomaly} 筆`],
      ["Excel 結構", "6 分頁 · A:M 共 13 欄 · 原幣 #,##0 · 股價 #,##0.00"],
    ];
    els.qaTable.innerHTML = rows
      .map(([k, v]) => `<tr><td>${escapeHtml(k)}</td><td class="tabular">${k === "官方來源" ? v : escapeHtml(v)}</td></tr>`)
      .join("");
    els.qaSheet.classList.add("open");
    els.qaSheet.setAttribute("aria-hidden", "false");
  }

  function closeSheet(el) {
    el.classList.remove("open");
    el.setAttribute("aria-hidden", "true");
  }

  async function loadReport(publishDate = null) {
    state.loading = true;
    els.listContainer.innerHTML = `<div class="status-box">正在向港交所下載並翻譯官方回購 Excel…</div>`;
    try {
      const qs = publishDate ? `?date=${encodeURIComponent(publishDate)}` : "";
      const res = await fetch(`/api/report${qs}`);
      if (!res.ok) {
        const err = await res.json().catch(() => ({}));
        throw new Error(err.detail || `載入失敗（HTTP ${res.status}）`);
      }
      const data = await res.json();
      state.report = data;
      state.selectedDate = data.publish_date;
      if (!state.dates.includes(data.publish_date)) {
        state.dates = [data.publish_date, ...state.dates].sort().reverse();
      }
      renderDatePills();
      renderSummary();
      renderList();
    } catch (err) {
      els.listContainer.innerHTML = `<div class="status-box">${escapeHtml(err.message)}</div>`;
      showToast(err.message);
    } finally {
      state.loading = false;
    }
  }

  async function exportFile(type) {
    if (!state.report) return;
    const isXlsx = type === "xlsx";
    const btn = isXlsx ? els.btnExportXlsx : els.btnExportXls;
    const origText = btn.textContent;
    btn.disabled = true;
    btn.textContent = isXlsx ? "正在產生中文 Excel…" : "下載中…";

    try {
      const url = `/api/export/${type}?date=${encodeURIComponent(state.report.publish_date)}`;
      const res = await fetch(url);
      if (!res.ok) throw new Error("匯出失敗，請重試");
      const blob = await res.blob();
      const filename = isXlsx ? state.report.xlsx_filename : state.report.xls_filename;
      const mime = isXlsx
        ? "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        : "application/vnd.ms-excel";

      const file = new File([blob], filename, { type: mime });
      // Prefer iOS native Share Sheet when supported (Save to Files / AirDrop / Open in Excel)
      if (navigator.canShare && navigator.canShare({ files: [file] })) {
        try {
          await navigator.share({ files: [file], title: filename });
          showToast("已開啟 iOS 分享選單");
          return;
        } catch (shareErr) {
          if (shareErr && shareErr.name === "AbortError") return;
        }
      }

      const dlUrl = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = dlUrl;
      a.download = filename;
      document.body.appendChild(a);
      a.click();
      a.remove();
      setTimeout(() => URL.revokeObjectURL(dlUrl), 3000);
      showToast(`已下載：${filename}`);
    } catch (err) {
      showToast(err.message || "匯出失敗");
    } finally {
      btn.disabled = false;
      btn.textContent = origText;
    }
  }

  // Event bindings
  els.datePills.addEventListener("click", (e) => {
    const btn = e.target.closest(".date-pill");
    if (!btn) return;
    const d = btn.dataset.date;
    if (d && d !== state.selectedDate) loadReport(d);
  });

  els.customDate.addEventListener("change", () => {
    if (els.customDate.value) loadReport(els.customDate.value);
  });

  document.querySelectorAll(".seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".seg-btn").forEach((b) => {
        b.classList.remove("active");
        b.setAttribute("aria-selected", "false");
      });
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      state.tab = btn.dataset.tab;
      renderList();
    });
  });

  els.currencyChips.addEventListener("click", (e) => {
    const chip = e.target.closest(".chip");
    if (!chip) return;
    state.currency = chip.dataset.curr;
    els.currencyChips.querySelectorAll(".chip").forEach((c) => {
      c.classList.toggle("active", c.dataset.curr === state.currency);
    });
    renderList();
  });

  els.searchInput.addEventListener("input", () => {
    state.query = els.searchInput.value;
    els.searchClear.classList.toggle("visible", state.query.length > 0);
    renderList();
  });

  els.searchClear.addEventListener("click", () => {
    els.searchInput.value = "";
    state.query = "";
    els.searchClear.classList.remove("visible");
    renderList();
  });

  els.btnExportXlsx.addEventListener("click", () => exportFile("xlsx"));
  els.btnExportXls.addEventListener("click", () => exportFile("xls"));
  els.btnRefresh.addEventListener("click", () => {
    showToast("正在重新抓取港交所資料…");
    loadReport(state.selectedDate);
  });

  els.btnQa.addEventListener("click", openQaSheet);
  els.qaCard.addEventListener("click", openQaSheet);
  els.detailClose.addEventListener("click", () => closeSheet(els.detailSheet));
  els.qaClose.addEventListener("click", () => closeSheet(els.qaSheet));

  [els.detailSheet, els.qaSheet].forEach((backdrop) => {
    backdrop.addEventListener("click", (e) => {
      if (e.target === backdrop) closeSheet(backdrop);
    });
  });

  els.btnTheme.addEventListener("click", () => {
    const root = document.documentElement;
    const current = root.getAttribute("data-theme");
    const isDark =
      current === "dark" ||
      (!current && window.matchMedia("(prefers-color-scheme: dark)").matches);
    root.setAttribute("data-theme", isDark ? "light" : "dark");
    showToast(isDark ? "已切換為淺色外觀" : "已切換為深色外觀");
  });

  // Register Service Worker
  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register("/sw.js").catch(() => {});
  }

  // Initial load: fetch recent dates + latest report in parallel
  async function init() {
    const datesPromise = fetch("/api/dates?limit=10")
      .then((r) => (r.ok ? r.json() : { dates: [] }))
      .then((d) => {
        state.dates = d.dates || [];
        renderDatePills();
      })
      .catch(() => {});

    await Promise.all([datesPromise, loadReport(null)]);
  }

  init();
})();
