// Admin dashboard queries: each one calls a function from DashboardFunctions.sql.
const { query } = require("../config/database");

const getOrderSummary = async (f, sortBy) => {
  const result = await query(
    `SELECT * FROM public.get_sale_order_summary(p_start_date => $1, p_end_date => $2, p_status => $3,
       p_product_type => $4, p_gender => $5, p_age_group => $6, p_sort_by => $7)`,
    [f.startDate, f.endDate, f.status, f.productType, f.gender, f.ageGroup, sortBy]
  );
  return result.rows;
};

const getGroupSummary = async (groupBy, f, sortBy, topN) => {
  const result = await query(
    `SELECT * FROM public.get_sale_group_summary(p_group_by => $1, p_start_date => $2, p_end_date => $3,
       p_status => $4, p_product_type => $5, p_gender => $6, p_age_group => $7, p_sort_by => $8, p_top_n => $9)`,
    [groupBy, f.startDate, f.endDate, f.status, f.productType, f.gender, f.ageGroup, sortBy, topN]
  );
  return result.rows;
};

const getRollupSummary = async (f) => {
  const result = await query(
    `SELECT * FROM public.get_sale_rollup_summary(p_start_date => $1, p_end_date => $2, p_status => $3,
       p_product_type => $4, p_gender => $5, p_age_group => $6)`,
    [f.startDate, f.endDate, f.status, f.productType, f.gender, f.ageGroup]
  );
  return result.rows;
};

module.exports = { getOrderSummary, getGroupSummary, getRollupSummary };
