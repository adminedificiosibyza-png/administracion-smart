-- ==============================================================================
-- 027 - EL PAGO GUARDA EL NOMBRE DEL TITULAR REGISTRADO
--
-- Problema: register_payment copiaba a cada pago el nombre que estaba GUARDADO en la cuota
-- (un texto), no el de la persona asignada como PROPIETARIO del departamento. Resultado: en el
-- libro de movimientos y en las cuotas pagadas podía salir "PROPIETARIO POR ASIGNAR" aunque el
-- departamento ya tuviera su persona registrada.
--
-- Arreglo: al registrar un pago se toma el nombre del titular actual (si lo hay), se actualiza
-- el nombre guardado en la cuota y ese mismo nombre queda en el pago. Si el departamento no
-- tiene titular, se conserva el nombre que ya tenía la cuota.
--
-- Solo cambia esta función (idéntica a la de la migración 019 salvo el nombre). No modifica datos
-- existentes ni tablas. Idempotente.
-- ==============================================================================
BEGIN;

CREATE OR REPLACE FUNCTION public.register_payment(
    p_unit_id UUID,
    p_period_month DATE,
    p_amount DECIMAL(10,2),
    p_payment_date DATE,
    p_method TEXT,
    p_operation_number TEXT DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS public.payments
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_building UUID;
    v_admin_name TEXT;
    v_period DATE := date_trunc('month', p_period_month)::date;
    v_fee public.maintenance_fees;
    v_pay public.payments;
    v_status TEXT;
    v_owner TEXT;
BEGIN
    SELECT building_id INTO v_building FROM public.units WHERE id = p_unit_id;
    IF v_building IS NULL OR NOT public.auth_is_admin_of(v_building) THEN
        RAISE EXCEPTION 'Acceso denegado: solo la administradora puede registrar pagos.';
    END IF;

    SELECT full_name INTO v_admin_name FROM public.user_profiles WHERE id = auth.uid();

    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'El monto pagado debe ser mayor a cero.';
    END IF;
    IF p_payment_date IS NULL OR p_payment_date > (now() AT TIME ZONE 'America/Lima')::date THEN
        RAISE EXCEPTION 'La fecha de pago es obligatoria y no puede ser futura.';
    END IF;
    IF p_method NOT IN ('Transferencia bancaria', 'Yape', 'Plin', 'Efectivo', 'Otro') THEN
        RAISE EXCEPTION 'Método de pago inválido.';
    END IF;
    IF p_method IN ('Transferencia bancaria', 'Yape', 'Plin') AND COALESCE(trim(p_operation_number), '') = '' THEN
        RAISE EXCEPTION 'El número de operación es obligatorio para el método seleccionado.';
    END IF;

    SELECT * INTO v_fee
      FROM public.maintenance_fees
     WHERE unit_id = p_unit_id AND period_month = v_period AND building_id = v_building
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No existe una cuota para ese departamento y período.';
    END IF;
    IF v_fee.status = 'PAGADO' THEN
        RAISE EXCEPTION 'La cuota de ese período ya figura como pagada.';
    END IF;

    -- Nombre del titular registrado (si lo hay); si no, el que ya tenía la cuota
    v_owner := COALESCE(public.unit_titular_name(v_fee.unit_id), v_fee.owner_name);
    IF v_owner IS DISTINCT FROM v_fee.owner_name THEN
        UPDATE public.maintenance_fees SET owner_name = v_owner WHERE id = v_fee.id;
        v_fee.owner_name := v_owner;
    END IF;

    INSERT INTO public.payments (
        building_id, fee_id, unit_id, unit_code, owner_name, period, period_month,
        amount, payment_date, method, operation_number, status, notes, registered_by
    ) VALUES (
        v_building, v_fee.id, v_fee.unit_id, v_fee.unit_code, v_fee.owner_name, v_fee.period, v_fee.period_month,
        p_amount, p_payment_date, p_method, NULLIF(trim(p_operation_number), ''), 'VERIFICADO',
        NULLIF(trim(COALESCE(p_notes, '')), ''), COALESCE(v_admin_name, 'Administración')
    ) RETURNING * INTO v_pay;

    v_status := public.recompute_fee_status(v_fee.id);

    INSERT INTO public.audit_logs (building_id, action, description, performed_by)
    VALUES (v_building, 'REGISTRO_PAGO',
            format('Registró pago de %s para Dpto %s por S/ %s (%s%s) - cuota: %s',
                   v_fee.period, v_fee.unit_code, p_amount, p_method,
                   CASE WHEN COALESCE(trim(p_operation_number), '') <> '' THEN ' Op: ' || trim(p_operation_number) ELSE '' END,
                   CASE v_status WHEN 'PAGADO' THEN 'pagada'
                                 WHEN 'MORA_PENDIENTE' THEN 'cuota cubierta, mora pendiente'
                                 ELSE 'pago parcial, sigue pendiente' END),
            COALESCE(v_admin_name, 'Administración'));

    RETURN v_pay;
END;
$$;

-- Mismos permisos de siempre: solo personas con sesión (la propia función exige ser administrador del edificio)
REVOKE EXECUTE ON FUNCTION public.register_payment(UUID, DATE, DECIMAL, DATE, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.register_payment(UUID, DATE, DECIMAL, DATE, TEXT, TEXT, TEXT) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';

-- ------------------------------------------------------------------------------
-- ROLLBACK (solo si hiciera falta): volver a ejecutar el bloque "4. Registrar pago" de
-- supabase/migrations/019_mora_pendiente.sql (la versión anterior de esta función).
-- ------------------------------------------------------------------------------
