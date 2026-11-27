-- ============================================================
-- Stage 1a: Create the project database
-- Run while connected to the default "postgres" database.
-- CREATE DATABASE cannot run inside a transaction block, so this
-- statement is kept in its own file.
-- If the database already exists, PostgreSQL returns an error and
-- changes nothing.
-- ============================================================

CREATE DATABASE solar_retail_analytics;
