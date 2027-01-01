// Admin dashboard handlers: read query filters, let the database check them.
const dashboardModel = require("../models/dashboardModel");

// The rules live in the database functions; here we only turn their
// SQLSTATE error codes into HTTP status codes.
const handleDbError = (err, res) => {
  switch (err.code) {
    case "22023":
      return res.status(400).json({ success: false, message: err.message });
    case "22P02":
      return res.status(400).json({ success: false, message: "Invalid input." });
    case "42501":
      return res.status(403).json({ success: false, message: err.message });
    case "P0002":
      return res.status(404).json({ success: false, message: err.message });
    case "23505":
      return res.status(409).json({ success: false, message: err.message });
    default:
      console.error(err);
      return res.status(500).json({ success: false, message: "Server error." });
  }
};

// Empty or missing query values become null (meaning "no filter").
const val = (v) => (v === undefined || v === "" ? null : v);
const readFilters = (q) => ({
  startDate: val(q.startDate),
  endDate: val(q.endDate),
  status: val(q.status),
  productType: val(q.productType),
  gender: val(q.gender),
  ageGroup: val(q.ageGroup),
});

const salesOrderSummary = async (req, res) => {
  try {
    const rows = await dashboardModel.getOrderSummary(readFilters(req.query), val(req.query.sortBy));
    res.json({ success: true, data: rows });
  } catch (err) {
    handleDbError(err, res);
  }
};

const salesGroupSummary = async (req, res) => {
  try {
    const { groupBy, sortBy, topN } = req.query;
    const rows = await dashboardModel.getGroupSummary(val(groupBy), readFilters(req.query), val(sortBy), val(topN));
    res.json({ success: true, data: rows });
  } catch (err) {
    handleDbError(err, res);
  }
};

const salesRollupSummary = async (req, res) => {
  try {
    const rows = await dashboardModel.getRollupSummary(readFilters(req.query));
    res.json({ success: true, data: rows });
  } catch (err) {
    handleDbError(err, res);
  }
};

module.exports = { salesOrderSummary, salesGroupSummary, salesRollupSummary };
