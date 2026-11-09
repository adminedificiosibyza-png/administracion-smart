-- ==============================================================================
-- 028 - PARKE10: QUITAR LAS CUOTAS DE NOVIEMBRE 2026 (generadas, sin pagos)
--
-- Contexto: PARKE10 tiene 52 cuotas de noviembre 2026, todas PENDIENTES y sin ningún pago, con
-- nombres cargados desde un listado. La cobranza empezará en diciembre, y los propietarios se
-- registrarán uno por uno en Usuarios y Accesos.
--
-- Qué hace: borra SOLO esas cuotas, y solo si cumplen TODO esto:
--   * son del edificio PARKE10, período noviembre 2026;
--   * están PENDIENTES;
--   * no tienen ningún pago.
-- NO borra departamentos, personas ni nada más. Si alguna cuota tuviera un pago, el script se
-- detiene sin borrar nada.
--
-- Cuándo ejecutarlo: DESPUÉS de la 027. Antes, conviene hacer el respaldo de nombres (consulta al
-- final de este archivo) y ejecutar la revisión previa.
-- ==============================================================================

-- REVISIÓN PREVIA (solo lectura): debe mostrar 52 cuotas, 52 pendientes y 0 con pagos.
SELECT count(*)                                                        AS cuotas_nov_2026,
       count(*) FILTER (WHERE f.status = 'PENDIENTE')                  AS pendientes,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM public.payments p WHERE p.fee_id = f.id)) AS con_pagos
  FROM public.maintenance_fees f
  JOIN public.buildings b ON b.id = f.building_id
 WHERE b.name = 'PARKE10' AND f.period_month = DATE '2026-11-01';

-- LIMPIEZA
BEGIN;

DO $$
DECLARE
    v_building UUID;
    v_total INT;
    v_blocked INT;
    v_deleted INT;
BEGIN
    SELECT id INTO v_building FROM public.buildings WHERE name = 'PARKE10';
    IF v_building IS NULL THEN RAISE EXCEPTION 'No se encontró el edificio PARKE10.'; END IF;

    SELECT count(*),
           count(*) FILTER (WHERE f.status <> 'PENDIENTE' OR EXISTS (SELECT 1 FROM public.payments p WHERE p.fee_id = f.id))
      INTO v_total, v_blocked
      FROM public.maintenance_fees f
     WHERE f.building_id = v_building AND f.period_month = DATE '2026-11-01';

    IF v_blocked > 0 THEN
        RAISE EXCEPTION 'Se detuvo sin borrar nada: % cuota(s) de noviembre ya tienen pagos o no están pendientes.', v_blocked;
    END IF;

    DELETE FROM public.maintenance_fees
     WHERE building_id = v_building AND period_month = DATE '2026-11-01' AND status = 'PENDIENTE'
       AND NOT EXISTS (SELECT 1 FROM public.payments p WHERE p.fee_id = maintenance_fees.id);
    GET DIAGNOSTICS v_deleted = ROW_COUNT;

    INSERT INTO public.audit_logs (building_id, action, description, performed_by)
    VALUES (v_building, 'ELIMINAR_CUOTAS',
            format('Se eliminaron %s cuotas de noviembre 2026 (generadas, sin pagos) antes de iniciar la cobranza', v_deleted),
            'Administración');

    RAISE NOTICE 'Cuotas eliminadas: %', v_deleted;
END $$;

COMMIT;

-- COMPROBACIÓN FINAL (solo lectura): debe seguir habiendo 52 departamentos y 0 cuotas.
SELECT (SELECT count(*) FROM public.units u JOIN public.buildings b ON b.id = u.building_id WHERE b.name = 'PARKE10') AS departamentos,
       (SELECT count(*) FROM public.maintenance_fees f JOIN public.buildings b ON b.id = f.building_id WHERE b.name = 'PARKE10') AS cuotas;

-- ------------------------------------------------------------------------------
-- RESPALDO DE NOMBRES (ejecutar ANTES, solo lectura): guarde el resultado como CSV si quiere conservar el listado.
--   SELECT f.unit_code AS departamento, f.owner_name AS nombre_cargado
--     FROM public.maintenance_fees f JOIN public.buildings b ON b.id = f.building_id
--    WHERE b.name = 'PARKE10' AND f.period_month = DATE '2026-11-01'
--    ORDER BY f.unit_code;
-- ------------------------------------------------------------------------------
