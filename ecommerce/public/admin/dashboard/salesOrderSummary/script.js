// Basic instructions are provided to guide students.
// Students are required to implement any additional code deem necessary
// for their app to work.
document.addEventListener("DOMContentLoaded", () => {
  const token = localStorage.getItem("token");
  const role = localStorage.getItem("role");

  // Redirect non-admins away
  if (!token || parseInt(role) !== 1) {
    window.location.href = "/auth/login";
    return;
  }

  const username = localStorage.getItem("username") || "Admin";
  document.getElementById("navUsername").textContent = username;

  setDefaultDates();
});

// Default range: from the start of all orders (blank) up to today.
// "Last 6 months" left the table empty, as the sample orders are from 2025.
function setDefaultDates() {
  document.getElementById("startDate").value = "";
  document.getElementById("endDate").value = formatDate(new Date());
}

// Local date as YYYY-MM-DD (toISOString uses UTC, which can be a day behind in Singapore).
function formatDate(date) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

// Escape text before putting it into the table's HTML.
function esc(v) {
  return String(v ?? "–").replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
}

const money = (v) => (v == null ? "–" : `S$${Number(v).toFixed(2)}`);

// =============================================================
// TODO: Implement this function to load the sales order summary
// This function should:
// 1. Read the filter values from the form
// 2. Send a GET request to the API endpoint with the filters
// 3. Display the results in the table 
// 4. Update the stat cards with the summary data
// =============================================================
const get = (id) => document.getElementById(id).value;

// Query string from the filter form plus any extra values.
// Only filled-in values are sent; the database checks them.
function filterParams(extra = {}) {
  const filters = {
    startDate: get("startDate"),
    endDate: get("endDate"),
    productType: get("productCategory"),
    gender: get("genderFilter"),
    status: get("statusFilter"),
    ageGroup: get("ageGroupFilter"),
    ...extra,
  };
  return new URLSearchParams(Object.entries(filters).filter(([, v]) => v));
}

async function loadSummary() {
  const msgEl = document.getElementById("message");
  msgEl.className = "message hidden";
  const params = filterParams({ sortBy: get("sortBy") });  // sorted by the database
  document.getElementById("resultCount").textContent = "Loading...";

  try {
    const res = await fetch(`/api/admin/dashboard/salesOrderSummary?${params}`, {
      headers: { Authorization: `Bearer ${localStorage.getItem("token")}` },
    });
    const data = await res.json();
    if (!res.ok) {
      clearTable();
      return showMessage(msgEl, data.message || "Failed to load data.", "error");
    }
    const rows = data.data;
    renderTable(rows);
    updateStatCards(rows);
  } catch (err) {
    clearTable();
    showMessage(msgEl, "Cannot reach the server. Please try again.", "error");
  }
}

// =============================================================
// TODO: Implement this function to render the table
// This function should:
// 1. Accept an array of rows as a parameter
// 2. Loop through the rows and generate HTML table rows
// 3. Dispaly the rows in the table body
// =============================================================
function renderTable(rows) {
  const tbody = document.getElementById("summaryTableBody");
  document.getElementById("resultCount").textContent =
    `${rows.length} record${rows.length === 1 ? "" : "s"} found`;

  if (rows.length === 0) {
    tbody.innerHTML = `<tr><td colspan="10" class="table-placeholder">
      <div class="placeholder-content"><div class="placeholder-icon">🔍</div>
      <p>No orders match these filters.</p></div></td></tr>`;
    return;
  }

  const genders = { M: "Male", F: "Female" };
  tbody.innerHTML = rows.map((r) => `
    <tr>
      <td><strong>#${r.orderId}</strong></td>
      <td>${new Date(r.orderDatetime).toLocaleDateString("en-SG", { day: "2-digit", month: "short", year: "numeric" })}</td>
      <td>${esc(r.customerName)}</td>
      <td>${genders[r.gender] || "–"}</td>
      <td>${esc(r.productName)}</td>
      <td>${esc(r.productType)}</td>
      <td>${r.quantity}</td>
      <td>${money(r.unitPrice)}</td>
      <td><strong>${money(r.totalAmount)}</strong></td>
      <td><span class="status-badge status-${esc(r.status).toLowerCase()}">${esc(r.status)}</span></td>
    </tr>`).join("");
}

// =============================================================
// TODO: Implement this function to update the stat cards
// This function should:
// 1. Accept an array of rows as a parameter
// 2. Calculate the total orders, total revenue, total customers
//    and average order value 
// 3. Display the values in the stat cards
// =============================================================
// Rows are order items, so orders and customers are counted once each.
// Cancelled orders are left out of revenue and the average.
function updateStatCards(rows) {
  const count = (list, key) => new Set(list.map((r) => r[key])).size;
  const paid = rows.filter((r) => r.status !== "CANCELLED");
  const revenue = paid.reduce((sum, r) => sum + Number(r.totalAmount), 0);
  const paidOrders = count(paid, "orderId");

  document.getElementById("statTotalOrders").textContent = count(rows, "orderId");
  document.getElementById("statTotalRevenue").textContent = money(revenue);
  document.getElementById("statTotalCustomers").textContent = count(rows, "customerName");
  document.getElementById("statAvgOrder").textContent = paidOrders ? money(revenue / paidOrders) : "–";
}

// Group Summary: totals per product, category, member or month, ranked by the
// database (get_sale_group_summary). Ties share a rank, so Top N can show more rows.
async function loadGroupSummary() {
  const msgEl = document.getElementById("groupMessage");
  const countEl = document.getElementById("groupCount");
  const tbody = document.getElementById("groupTableBody");
  const groupBy = get("groupBy");
  const select = document.getElementById("groupBy");
  document.getElementById("groupNameHead").textContent = select.options[select.selectedIndex].text;
  msgEl.className = "message hidden";
  countEl.textContent = "Loading...";

  try {
    const params = filterParams({ groupBy, sortBy: get("groupSort"), topN: get("topN") });
    const res = await fetch(`/api/admin/dashboard/salesGroupSummary?${params}`, {
      headers: { Authorization: `Bearer ${localStorage.getItem("token")}` },
    });
    const data = await res.json();
    if (!res.ok) {
      tbody.innerHTML = "";
      countEl.textContent = "No data loaded";
      return showMessage(msgEl, data.message || "Failed to load data.", "error");
    }

    const rows = data.data;
    countEl.textContent = `${rows.length} group${rows.length === 1 ? "" : "s"}`;
    // Growth is only worked out per month (change from the month before).
    const growth = (g) => (g == null ? "–" : `${g > 0 ? "+" : ""}${g}%`);
    tbody.innerHTML = rows.length
      ? rows.map((r) => `
        <tr>
          <td><strong>#${r.rankNo}</strong></td>
          <td>${esc(r.groupName)}</td>
          <td>${r.orderCount}</td>
          <td>${r.totalQuantity}</td>
          <td><strong>${money(r.totalRevenue)}</strong></td>
          <td>${growth(r.growthPct)}</td>
        </tr>`).join("")
      : `<tr><td colspan="6" class="table-placeholder">No orders match these filters.</td></tr>`;
  } catch (err) {
    tbody.innerHTML = "";
    countEl.textContent = "No data loaded";
    showMessage(msgEl, "Cannot reach the server. Please try again.", "error");
  }
}

// Category Subtotals: sales per product, a subtotal per category and a grand
// total, all worked out by the database (get_sale_rollup_summary).
async function loadRollupSummary() {
  const msgEl = document.getElementById("rollupMessage");
  const countEl = document.getElementById("rollupCount");
  const tbody = document.getElementById("rollupTableBody");
  msgEl.className = "message hidden";
  countEl.textContent = "Loading...";

  try {
    const res = await fetch(`/api/admin/dashboard/salesRollupSummary?${filterParams()}`, {
      headers: { Authorization: `Bearer ${localStorage.getItem("token")}` },
    });
    const data = await res.json();
    if (!res.ok) {
      tbody.innerHTML = "";
      countEl.textContent = "No data loaded";
      return showMessage(msgEl, data.message || "Failed to load data.", "error");
    }

    const rows = data.data;
    const products = rows.filter((r) => r.rowType === "Product").length;
    countEl.textContent = `${products} product${products === 1 ? "" : "s"}`;
    // Subtotal and grand total rows are bold.
    const cell = (r, text) => (r.rowType === "Product" ? text : `<strong>${text}</strong>`);
    tbody.innerHTML = products
      ? rows.map((r) => `
        <tr>
          <td>${cell(r, esc(r.category))}</td>
          <td>${cell(r, r.rowType === "Product" ? esc(r.productName) : r.rowType)}</td>
          <td>${cell(r, r.orderCount)}</td>
          <td>${cell(r, r.totalQuantity)}</td>
          <td>${cell(r, money(r.totalRevenue))}</td>
        </tr>`).join("")
      : `<tr><td colspan="5" class="table-placeholder">No orders match these filters.</td></tr>`;
  } catch (err) {
    tbody.innerHTML = "";
    countEl.textContent = "No data loaded";
    showMessage(msgEl, "Cannot reach the server. Please try again.", "error");
  }
}

function clearTable() {
  const tbody = document.getElementById("summaryTableBody");
  const countEl = document.getElementById("resultCount");
  countEl.textContent = "No data loaded";
  tbody.innerHTML = `
    <tr>
      <td colspan="10" class="table-placeholder">
        <div class="placeholder-content">
          <div class="placeholder-icon">📊</div>
          <p>Use the filters above and click <strong>Search</strong> to load data.</p>
        </div>
      </td>
    </tr>`;

  // Reset stat cards
  ["statTotalOrders", "statTotalRevenue", "statTotalCustomers", "statAvgOrder"]
    .forEach((id) => {
      document.getElementById(id).textContent = "–";
    });
}

function resetFilters() {
  setDefaultDates();
  document.getElementById("productCategory").value = "";
  document.getElementById("sortBy").value = "order_date";
  document.getElementById("genderFilter").value = "";
  document.getElementById("statusFilter").value = "";
  document.getElementById("ageGroupFilter").value = "";

  clearTable();
  document.getElementById("message").className = "message hidden";
}

// =============================================================
// TODO: Implement this function to export the table as CSV
// This function should:
// 1. Read the table rows from the HTML table
// 2. Convert the rows to CSV format
// 3. Trigger a file download
// =============================================================
function exportCSV() {
  const table = document.getElementById("summaryTable");
  const msgEl = document.getElementById("message");
  // Data rows only: the placeholder row ("click Search" / "no orders") is skipped.
  const body = [...table.tBodies[0].rows].filter((tr) => !tr.querySelector(".table-placeholder"));
  if (body.length === 0) {
    return showMessage(msgEl, "No data to export. Please search first.", "error");
  }

  // Quote every cell; a leading = + - @ gets a ' so Excel will not run it as a formula.
  const cell = (td) => {
    const text = td.textContent.trim().replace(/^[=+\-@]/, "'$&");
    return `"${text.replace(/"/g, '""')}"`;
  };
  const csv = [table.tHead.rows[0], ...body]
    .map((tr) => [...tr.cells].map(cell).join(","))
    .join("\r\n");

  // The BOM makes Excel read the file as UTF-8 (for "S$" and "–").
  const url = URL.createObjectURL(new Blob(["﻿" + csv], { type: "text/csv;charset=utf-8" }));
  const link = document.createElement("a");
  link.href = url;
  link.download = `sales_order_summary_${formatDate(new Date())}.csv`;
  link.click();
  URL.revokeObjectURL(url);
}

function showMessage(el, msg, type) {
  el.textContent = msg;
  el.className = `message ${type}`;
}

function logout() {
  localStorage.clear();
  window.location.href = "/auth/login";
}