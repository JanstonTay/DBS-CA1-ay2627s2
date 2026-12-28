# DBS CA1: HydroMax Shop

ST0525 Database Systems CA1, by Janston Tay (P2523075).

I built three features on top of the starter shop: reviews, comments on reviews (with replies), and the admin sales dashboard. The rules for each one (who can review what, who can comment, what counts as a valid filter) are checked inside the stored procedures and functions, not in Node.js. The controllers only turn the database's error codes into HTTP status codes.

## What you need

- Node.js (I used v24)
- PostgreSQL (I used 18) and pgAdmin
- The `ecommerce_restore.sql` file from BrightSpace

## Setting up the database

1. In pgAdmin, create a database called `ecommerce` and restore `ecommerce_restore.sql` into it. This gives you the 5 starter tables and their data, the same as the setup guide.
2. Open the Query Tool on `ecommerce` and run my files from the `ecommerce` folder in this order:
   1. `CreateReviewCommentTables.sql` (the review, review_vote and comment tables)
   2. `ReviewProcedures.sql`
   3. `CommentProcedures.sql`
   4. `DashboardFunctions.sql`

The order matters because the comment procedures use the review tables. None of the files change the 5 starter tables. The new tables start empty, so you'll need to log in and write a few reviews to see anything on the product pages.

## Running the app

```
cd ecommerce
npm install
npm start
```

Before starting, open `ecommerce/.env` and change `DB_USER` and `DB_PASSWORD` to your own PostgreSQL login. Everything else in there can stay as it is.

If it worked, the terminal shows `Server running on http://localhost:3000`. Open that link and you'll land on the login page. `npm run dev` also works if you want nodemon to restart it when files change.

## Logging in

The login page lists two demo accounts from the starter data. `admin` goes straight to the dashboard. `johnsmith` is a normal member and goes to the product list.

To try reviews, log in as a member who has a completed order for that product. johnsmith has several. To try comments, open a product that already has a review, then log in as someone other than the review's author. The author can't start a new comment thread on their own review, but they can reply to other people's comments.

## Where to look

| Feature | Database | Back end | Pages |
|---|---|---|---|
| Reviews | `ReviewProcedures.sql` | `routes/reviews.js`, `controllers/reviewController.js`, `models/reviewModel.js` | `public/review/` (create, retrieve/all, update, delete) |
| Comments | `CommentProcedures.sql` | `routes/comments.js`, `controllers/commentController.js`, `models/commentModel.js` | `public/product/retrieve/` (under each review) |
| Dashboard | `DashboardFunctions.sql` | `routes/dashboard.js`, `controllers/dashboardController.js`, `models/dashboardModel.js` | `public/admin/dashboard/salesOrderSummary/` |

## A few things worth knowing

- All the starter orders are from January to May 2025. The dashboard used to default to the last 6 months, which showed nothing, so I left the start date blank by default instead.
- Orders 29, 30 and 31 have no items in the starter data. They still show on the dashboard, with a dash where the product would be and S$0.00 as the amount.
- `sale_order_item` doesn't store the price that was paid, and I wasn't allowed to change the starter tables, so revenue is worked out as quantity times the product's current price.
- When someone deletes a comment that has replies, it stays in the thread as "[deleted]" so the replies still make sense. Comments with no replies are removed completely.
- Deleting a review also deletes all of its comments.
