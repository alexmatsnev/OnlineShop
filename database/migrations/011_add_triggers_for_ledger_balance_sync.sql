-- =========================================================
-- 011_add_triggers_for_ledger_balance_sync.sql
-- Purpose:  Add triggers that sync the ledger table with customers.balance.
--           The ledger table is the source of truth and updating goes
--           from the ledger table to the balance column of the customers.
--           Also adds guards: direct balance updates are rejected, new
--           customers must start with balance 0, and the ledger is
--           append-only (no UPDATE, DELETE or TRUNCATE).
--           Replaces pay_order and transfer_balance so they only insert
--           ledger rows and let the trigger update the balances.
-- Depends:  Migrations 000, 002, 004, 009, 010.
-- Notes:    Runs in a single transaction.
--           From now on balances change ONLY through inserts into
--           balance_transactions, e.g. a deposit:
--             INSERT INTO balance_transactions (customer_id, amount, type)
--             VALUES (1, 5000, 'deposit');
--           Reversible by dropping the triggers and trigger functions and
--           restoring pay_order (migration 009) and transfer_balance
--           (migration 010).
--
-- Run as alex_mav, connected to online_shop:
--   psql -U alex_mav -d online_shop -v ON_ERROR_STOP=1 -f migrations/011_add_triggers_for_ledger_balance_sync.sql
-- =========================================================

BEGIN;

SET LOCAL lock_timeout = '5s';

-- Block writes to both tables until COMMIT, so no balance or ledger row
-- can change between the pre-check and the moment the triggers exist
LOCK TABLE customers, balance_transactions IN SHARE ROW EXCLUSIVE MODE;

-- Pre-check: existing totals in the ledger equal the customers' balances
DO $$
DECLARE
    bad_ids TEXT;
BEGIN
    SELECT string_agg(c.customer_id::text, ', ' ORDER BY c.customer_id)
    INTO bad_ids
    FROM customers AS c
    LEFT JOIN (
        SELECT customer_id, sum(amount) AS ledger_sum
        FROM balance_transactions
        GROUP BY customer_id
    ) AS l ON l.customer_id = c.customer_id
    WHERE c.balance <> COALESCE(l.ledger_sum, 0);

    IF bad_ids IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 011 failed: the ledger totals do not match the balances for customers %', bad_ids
            USING HINT = 'Run the reset script to restore a consistent state and apply this migration again.';
    END IF;
END $$;

-- Changes: create trigger's functions

-- Applies each new ledger row to the customer's balance
CREATE FUNCTION trg_fn_sync_balance_from_ledger() RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    -- relative update: safe with concurrent inserts for the same customer;
    -- CHECK (balance >= 0) rejects overdrafts and rolls back the ledger row
    UPDATE customers
    SET balance = balance + NEW.amount
    WHERE customer_id = NEW.customer_id;

    RETURN NULL;    -- after insert: return value is ignored
END;
$$;

-- Rejects direct balance updates
CREATE FUNCTION trg_fn_reject_balance_change() RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    -- allow updates made from inside another trigger (the ledger sync):
    -- a direct UPDATE fires this trigger at depth 1, an update made by
    -- the sync trigger fires it at depth 2
    IF pg_trigger_depth() > 1 THEN
        RETURN NEW;
    END IF;

    -- block manual update
    RAISE EXCEPTION '% on table %.% is not allowed (trigger %). '
                    'Balance can not be updated directly! '
                    'Insert a row into balance_transactions instead.',
        TG_OP, TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_NAME;
END;
$$;

-- Rejects new customers inserted with a non-zero balance
CREATE FUNCTION trg_fn_reject_non_zero_new_balance() RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'New customers must start with balance 0, got %', NEW.balance
        USING HINT = 'Insert the customer, then add a ''deposit'' row to balance_transactions.';
END;
$$;

-- Rejects any change to existing ledger rows
CREATE FUNCTION trg_fn_reject_ledger_change() RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION '% on table %.% is not allowed (trigger %). '
                    'Ledger is append-only!',
        TG_OP, TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_NAME;
END;
$$;


-- create triggers
-- trigger that syncs the ledger with customers balance
CREATE TRIGGER trg_balance_transactions_sync_balance
    AFTER INSERT ON balance_transactions
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_sync_balance_from_ledger();

-- trigger that guards customers balance from manual change
CREATE TRIGGER trg_customers_balance_guard
    BEFORE UPDATE OF balance ON customers
    FOR EACH ROW
    WHEN (OLD.balance IS DISTINCT FROM NEW.balance)
    EXECUTE FUNCTION trg_fn_reject_balance_change();

-- trigger that rejects a new customer being inserted with a non-zero balance
CREATE TRIGGER trg_customers_reject_non_zero_new_balance
    BEFORE INSERT ON customers
    FOR EACH ROW
    WHEN (NEW.balance <> 0)
    EXECUTE FUNCTION trg_fn_reject_non_zero_new_balance();

-- trigger that rejects update or delete of the ledger
CREATE TRIGGER trg_balance_transactions_reject_change
    BEFORE UPDATE OR DELETE ON balance_transactions
    FOR EACH ROW
    EXECUTE FUNCTION trg_fn_reject_ledger_change();

-- trigger that rejects truncate of the ledger
CREATE TRIGGER trg_balance_transactions_reject_truncate
    BEFORE TRUNCATE ON balance_transactions
    FOR EACH STATEMENT
    EXECUTE FUNCTION trg_fn_reject_ledger_change();


-- update pay_order procedure from the migration 009
CREATE OR REPLACE PROCEDURE pay_order(
    p_order_id  INTEGER,
    INOUT new_balance NUMERIC DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_customer_id  orders.customer_id%TYPE;
    v_status       orders.status%TYPE;
    v_total        customers.balance%TYPE;
    v_balance      customers.balance%TYPE;
BEGIN
    -- 1. Lock the order first (always order -> customer, to avoid deadlocks)
    SELECT customer_id, status
    INTO v_customer_id, v_status
    FROM orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order % does not exist', p_order_id
            USING ERRCODE = 'no_data_found';
    END IF;

    IF v_status <> 'new' THEN
        RAISE EXCEPTION 'Order % cannot be paid: its status is %', p_order_id, v_status
            USING HINT = 'Only orders with status ''new'' can be paid.';
    END IF;

    -- 2. Order total
    SELECT sum(quantity * unit_price)
    INTO v_total
    FROM order_items
    WHERE order_id = p_order_id;

    IF v_total IS NULL THEN
        RAISE EXCEPTION 'Order % has no items', p_order_id;
    END IF;

    -- 3. Lock the customer and check the balance
    SELECT balance
    INTO v_balance
    FROM customers
    WHERE customer_id = v_customer_id
    FOR UPDATE;

    IF v_balance < v_total THEN
        RAISE EXCEPTION 'Insufficient balance to pay order %', p_order_id
            USING DETAIL = format('Order total: %s, balance of customer %s: %s',
                                  v_total, v_customer_id, v_balance),
                  HINT   = 'Top up the balance and try again.';
    END IF;

    -- 4. Ledger row, while order and customer are locked.
    --    The charge to the customer is applied by the ledger trigger.
    INSERT INTO balance_transactions (customer_id, amount, type, order_id)
    VALUES (v_customer_id, -v_total, 'payment', p_order_id);

    -- Return the new balance (the trigger's update is visible
    -- inside the same transaction)
    SELECT balance
    INTO new_balance
    FROM customers
    WHERE customer_id = v_customer_id;

    -- 5. Mark the order as paid
    UPDATE orders
    SET status = 'paid'
    WHERE order_id = p_order_id;
END;
$$;

-- update transfer_balance procedure from the migration 010
CREATE OR REPLACE PROCEDURE transfer_balance(
    p_from_customer_id  INTEGER,
    p_to_customer_id    INTEGER,
    p_amount            NUMERIC,
    INOUT from_balance  NUMERIC DEFAULT NULL,
    INOUT to_balance    NUMERIC DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_locked_count  INTEGER;
    v_balance       customers.balance%TYPE;
BEGIN
    -- 1. Validate the arguments
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'Transfer amount must be positive, got %', p_amount;
    END IF;

    IF p_amount <> round(p_amount, 2) THEN
        RAISE EXCEPTION 'Transfer amount % has more than two decimal places', p_amount;
    END IF;

    IF p_from_customer_id = p_to_customer_id THEN
        RAISE EXCEPTION 'Cannot transfer from customer % to the same customer', p_from_customer_id;
    END IF;

    -- 2. Lock BOTH customers in customer_id order (prevents deadlocks
    --    between opposite transfers) and check that both exist
    PERFORM 1
    FROM customers
    WHERE customer_id IN (p_from_customer_id, p_to_customer_id)
    ORDER BY customer_id
    FOR UPDATE;

    GET DIAGNOSTICS v_locked_count = ROW_COUNT;

    IF v_locked_count <> 2 THEN
        RAISE EXCEPTION 'Customer % or customer % does not exist',
                        p_from_customer_id, p_to_customer_id
            USING ERRCODE = 'no_data_found';
    END IF;

    -- 3. Check the source balance (read AFTER locking: it is current
    --    and cannot change until this transaction ends)
    SELECT balance
    INTO v_balance
    FROM customers
    WHERE customer_id = p_from_customer_id;

    IF v_balance < p_amount THEN
        RAISE EXCEPTION 'Insufficient balance for transfer from customer %', p_from_customer_id
            USING DETAIL = format('Transfer amount: %s, balance: %s', p_amount, v_balance),
                  HINT   = 'Top up the balance or transfer a smaller amount.';
    END IF;

    -- 4. Ledger rows for both sides.
    --    Both balances are updated by the ledger trigger.
    INSERT INTO balance_transactions (customer_id, amount, type)
    VALUES (p_from_customer_id, -p_amount, 'transfer_out'),
           (p_to_customer_id,    p_amount, 'transfer_in');

    -- 5. Return both new balances into the INOUT args
    SELECT balance
    INTO from_balance
    FROM customers
    WHERE customer_id = p_from_customer_id;

    SELECT balance
    INTO to_balance
    FROM customers
    WHERE customer_id = p_to_customer_id;
END;
$$;

-- Post-check: nothing to verify (no data is changed; errors above
-- abort the transaction)

-- Record the migration
INSERT INTO schema_migrations (version, description)
VALUES ('011', 'add triggers for ledger balance sync');

COMMIT;
