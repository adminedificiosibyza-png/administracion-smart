-- ==============================================================================
-- 029 - CONDONAR LA MORA DE UNA CUOTA
--
--  * La mora de una cuota puede condonarse por completo (queda en S/ 0), con motivo y constancia
--    de quién la condonó y cuándo. Es reversible.
--  * Una cuota con la cuota base cubierta y solo la mora pendiente ("Mora pendiente") pasa a
--    "Pagado" al condonar.
--  * No se condona una cuota ya pagada con su mora, ni una a la que ya se le pagó parte de la mora.
--
-- No modifica cuotas existentes ni borra datos: agrega columnas (todas "no condonadas") y dos
-- funciones. Idempotente. Revisión previa y comprobación al final de este archivo.
-- ==============================================================================
BEGIN;

-- 1. Datos de la condonación en la cuota -----------------------------------------------------------
ALTER TABLE public.maintenance_fees
    ADD COLUMN IF NOT EXISTS mora_waived        BOOLEAN       NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS mora_waived_amount NUMERIC(10,2) NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS mora_waiver_reason TEXT,
    ADD COLUMN IF NOT EXISTS mora_waived_by     TEXT,
    ADD COLUMN IF NOT EXISTS mora_waived_at     TIMESTAMPTZ;

-- 2. Los importes que guarda la propia cuota también respetan la condonación -------------------------
CREATE OR REPLACE FUNCTION public.compute_fee_amounts()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_days INT;
    v_interest DECIMAL(10,2);
BEGIN
    -- El período sale de la fecha de vencimiento (fecha real)
    NEW.period_month := date_trunc('month', NEW.due_date)::date;

    SELECT c.days_late, c.interest_amount INTO v_days, v_interest
      FROM public.calc_fee_late(
               NEW.building_id, NEW.fee_amount, NEW.due_date,
               public.fee_reference_date(NEW.status, NEW.payment_date)) c;

    IF NEW.mora_waived THEN v_interest := 0; END IF;

    NEW.days_late := v_days;
    NEW.interest_amount := v_interest;
    NEW.total_amount := NEW.fee_amount + v_interest;
    NEW.total_pending := CASE WHEN NEW.status = 'PAGADO' THEN 0 ELSE NEW.fee_amount + v_interest END;
    RETURN NEW;
END;
$$;

-- 3. Vista de cobranza: la mora condonada vale cero (las columnas nuevas van al final) ---------------
CREATE OR REPLACE VIEW public.vw_maintenance_fees_calc
WITH (security_invoker = true) AS
SELECT
    f.id, f.building_id, f.unit_id, f.unit_code,
    (CASE WHEN f.status = 'PAGADO' THEN f.owner_name
          ELSE COALESCE(public.unit_titular_name(f.unit_id), f.owner_name) END)::varchar(200) AS owner_name,
    f.period, f.period_month, f.due_date, f.fee_amount,
    c.days_late,
    CASE WHEN f.mora_waived THEN 0::numeric ELSE c.interest_amount END AS interest_amount,
    (f.fee_amount + CASE WHEN f.mora_waived THEN 0::numeric ELSE c.interest_amount END) AS total_amount,
    CASE WHEN f.status = 'PAGADO' THEN 0
         ELSE (f.fee_amount + CASE WHEN f.mora_waived THEN 0::numeric ELSE c.interest_amount END) END AS total_pending,
    f.status, f.payment_date, f.created_at,
    f.mora_waived, f.mora_waived_amount, f.mora_waiver_reason, f.mora_waived_at
FROM public.maintenance_fees f
CROSS JOIN LATERAL public.calc_fee_late(
    f.building_id, f.fee_amount, f.due_date,
    public.fee_reference_date(f.status, f.payment_date)) c;

GRANT SELECT ON public.vw_maintenance_fees_calc TO authenticated;

-- 4. El estado de la cuota (Pagado / Mora pendiente) también ignora la mora condonada ---------------
CREATE OR REPLACE FUNCTION public.recompute_fee_status(p_fee_id UUID)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_fee public.maintenance_fees;
    r RECORD;
    v_cum DECIMAL(10,2) := 0;
    v_cover DATE;
    v_mora DECIMAL(10,2);
    v_status TEXT;
BEGIN
    SELECT * INTO v_fee FROM public.maintenance_fees WHERE id = p_fee_id FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF v_fee.status = 'POR_VERIFICAR' THEN RETURN v_fee.status; END IF;  -- estado en desuso: no se toca

    -- Fecha en que los pagos acumulados cubrieron la cuota base
    FOR r IN SELECT amount, payment_date FROM public.payments
              WHERE fee_id = p_fee_id AND status <> 'RECHAZADO'
              ORDER BY payment_date, registered_at LOOP
        v_cum := v_cum + r.amount;
        IF v_cover IS NULL AND v_cum >= v_fee.fee_amount THEN
            v_cover := r.payment_date;
        END IF;
    END LOOP;

    IF v_cover IS NULL THEN
        v_status := 'PENDIENTE';
        UPDATE public.maintenance_fees SET status = v_status, payment_date = NULL WHERE id = p_fee_id;
    ELSE
        IF v_fee.mora_waived THEN
            v_mora := 0;
        ELSE
            SELECT c.interest_amount INTO v_mora
              FROM public.calc_fee_late(v_fee.building_id, v_fee.fee_amount, v_fee.due_date, v_cover) c;
        END IF;
        v_status := CASE WHEN v_cum >= v_fee.fee_amount + COALESCE(v_mora, 0) THEN 'PAGADO' ELSE 'MORA_PENDIENTE' END;
        UPDATE public.maintenance_fees SET status = v_status, payment_date = v_cover WHERE id = p_fee_id;
    END IF;
    RETURN v_status;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.recompute_fee_status(UUID) FROM PUBLIC, anon;

-- 5. Condonar la mora de una cuota ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.waive_fee_mora(p_fee_id UUID, p_reason TEXT)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_fee public.maintenance_fees;
    v_reason TEXT := trim(COALESCE(p_reason, ''));
    v_paid NUMERIC;
    v_mora NUMERIC;
    v_admin TEXT;
    v_status TEXT;
BEGIN
    SELECT * INTO v_fee FROM public.maintenance_fees WHERE id = p_fee_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'La cuota no existe.'; END IF;
    IF NOT public.auth_is_admin_of(v_fee.building_id) THEN
        RAISE EXCEPTION 'Acceso denegado: solo la administración del edificio puede condonar mora.';
    END IF;
    IF char_length(v_reason) < 3 THEN RAISE EXCEPTION 'Indique el motivo de la condonación.'; END IF;
    IF v_fee.mora_waived THEN RAISE EXCEPTION 'La mora de esta cuota ya está condonada.'; END IF;
    IF v_fee.status = 'PAGADO' THEN
        RAISE EXCEPTION 'La cuota ya está pagada (con su mora): no hay mora por condonar.';
    END IF;

    SELECT COALESCE(SUM(amount), 0) INTO v_paid
      FROM public.payments WHERE fee_id = v_fee.id AND status <> 'RECHAZADO';
    IF v_paid > v_fee.fee_amount THEN
        RAISE EXCEPTION 'A esta cuota ya se le pagó parte de la mora; no se puede condonar.';
    END IF;

    SELECT c.interest_amount INTO v_mora
      FROM public.calc_fee_late(v_fee.building_id, v_fee.fee_amount, v_fee.due_date,
                                public.fee_reference_date(v_fee.status, v_fee.payment_date)) c;
    IF COALESCE(v_mora, 0) <= 0 THEN RAISE EXCEPTION 'Esta cuota no tiene mora por condonar.'; END IF;

    SELECT full_name INTO v_admin FROM public.user_profiles WHERE id = auth.uid();

    UPDATE public.maintenance_fees
       SET mora_waived = TRUE, mora_waived_amount = v_mora, mora_waiver_reason = v_reason,
           mora_waived_by = COALESCE(v_admin, 'Administración'), mora_waived_at = now()
     WHERE id = v_fee.id;

    v_status := public.recompute_fee_status(v_fee.id);   -- si solo faltaba la mora, la cuota pasa a Pagado

    INSERT INTO public.audit_logs (building_id, action, description, performed_by)
    VALUES (v_fee.building_id, 'CONDONAR_MORA',
            format('Condonó la mora de %s del Dpto %s por S/ %s. Motivo: %s', v_fee.period, v_fee.unit_code, to_char(v_mora, 'FM999990.00'), v_reason),
            COALESCE(v_admin, 'Administración'));

    RETURN jsonb_build_object('status', v_status, 'waived', v_mora);
END;
$$;

-- 6. Revertir una condonación ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.restore_fee_mora(p_fee_id UUID, p_reason TEXT)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_fee public.maintenance_fees;
    v_reason TEXT := trim(COALESCE(p_reason, ''));
    v_admin TEXT;
    v_status TEXT;
BEGIN
    SELECT * INTO v_fee FROM public.maintenance_fees WHERE id = p_fee_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'La cuota no existe.'; END IF;
    IF NOT public.auth_is_admin_of(v_fee.building_id) THEN
        RAISE EXCEPTION 'Acceso denegado: solo la administración del edificio puede revertir una condonación.';
    END IF;
    IF NOT v_fee.mora_waived THEN RAISE EXCEPTION 'La mora de esta cuota no está condonada.'; END IF;
    IF char_length(v_reason) < 3 THEN RAISE EXCEPTION 'Indique el motivo para revertir la condonación.'; END IF;

    SELECT full_name INTO v_admin FROM public.user_profiles WHERE id = auth.uid();

    UPDATE public.maintenance_fees
       SET mora_waived = FALSE, mora_waived_amount = 0, mora_waiver_reason = NULL, mora_waived_by = NULL, mora_waived_at = NULL
     WHERE id = v_fee.id;

    v_status := public.recompute_fee_status(v_fee.id);   -- si ya estaba pagada solo por la condonación, vuelve a "Mora pendiente"

    INSERT INTO public.audit_logs (building_id, action, description, performed_by)
    VALUES (v_fee.building_id, 'REVERTIR_CONDONACION',
            format('Revirtió la condonación de mora de %s del Dpto %s (eran S/ %s; motivo original: %s). Motivo: %s',
                   v_fee.period, v_fee.unit_code, to_char(v_fee.mora_waived_amount, 'FM999990.00'), COALESCE(v_fee.mora_waiver_reason, '-'), v_reason),
            COALESCE(v_admin, 'Administración'));

    RETURN jsonb_build_object('status', v_status);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.waive_fee_mora(UUID, TEXT), public.restore_fee_mora(UUID, TEXT) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.waive_fee_mora(UUID, TEXT), public.restore_fee_mora(UUID, TEXT) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';

-- ------------------------------------------------------------------------------
-- COMPROBACIÓN (solo lectura, ejecutar después): debe dar 5 columnas, 2 funciones y 0 cuotas condonadas.
--   select (select count(*) from information_schema.columns where table_schema='public' and table_name='maintenance_fees'
--             and column_name like 'mora_waive%') as columnas,
--          (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
--            where n.nspname='public' and p.proname in ('waive_fee_mora','restore_fee_mora')) as funciones,
--          (select count(*) from public.maintenance_fees where mora_waived) as condonadas;
--
-- ROLLBACK (solo si hiciera falta; NO ejecutar normalmente): volver a ejecutar el bloque de la vista en
-- 011_departamentos_y_titulares.sql, la función recompute_fee_status de 019_mora_pendiente.sql y compute_fee_amounts de
-- 002_cobranza_periodos_mora_comprobantes.sql; luego:
--   DROP FUNCTION IF EXISTS public.waive_fee_mora(UUID, TEXT);
--   DROP FUNCTION IF EXISTS public.restore_fee_mora(UUID, TEXT);
--   ALTER TABLE public.maintenance_fees DROP COLUMN IF EXISTS mora_waived, DROP COLUMN IF EXISTS mora_waived_amount,
--     DROP COLUMN IF EXISTS mora_waiver_reason, DROP COLUMN IF EXISTS mora_waived_by, DROP COLUMN IF EXISTS mora_waived_at;
-- ------------------------------------------------------------------------------
