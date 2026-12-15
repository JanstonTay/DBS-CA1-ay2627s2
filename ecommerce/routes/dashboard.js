// Admin dashboard API: every route needs a valid token from an admin (role 1).
const express = require("express");
const router = express.Router();
const dashboardController = require("../controllers/dashboardController");
const { verifyToken, verifyAdmin } = require("../middleware/auth");

router.use(verifyToken, verifyAdmin);

router.get("/salesOrderSummary", dashboardController.salesOrderSummary);
router.get("/salesGroupSummary", dashboardController.salesGroupSummary);
router.get("/salesRollupSummary", dashboardController.salesRollupSummary);

module.exports = router;
