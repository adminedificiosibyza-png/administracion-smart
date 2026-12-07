-- ==============================================================================
-- MIGRACIÓN 033: ACCESO "SOLO CONSULTA" (contabilidad)
--   Rol nuevo 'consulta': ve TODOS los edificios (Dashboard, Cobranza, Reporte de
--   Cuotas, detalle de pagos y comprobantes). No puede registrar, editar, subir
--   ni borrar nada.
-- ------------------------------------------------------------------------------
-- Requisitos: migraciones 007 a 032.
--
-- SEGURIDAD DE LO EXISTENTE
--   * No modifica ningún usuario, asignación ni dato.
--   * No cambia ni borra ninguna política existente: solo AGREGA políticas de
--     LECTURA que se cumplen únicamente para el rol 'consulta'.
--   * get_auth_user_profile() y auth_is_admin_of() NO se tocan: para la base, una
--     cuenta 'consulta' no es administradora, así que todas las funciones de
--     registro la rechazan.
--   * get_my_context() y unit_titular_name() se redefinen igual que antes, solo
--     añadiendo el caso 'consulta'.
-- ==============================================================================

BEGIN;

-- 1. Permitir el rol 'consulta' ------------------------------------------------------
DO $$
DECLARE c RECORD;
BEGIN
    FOR c IN
        SELECT con.conname
          FROM pg_constraint con
          JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = ANY (con.conkey)
         WHERE con.conrelid = 'public.user_profiles'::regclass
           AND con.contype = 'c' AND a.attname = 'role'
    LOOP
        EXECUTE format('ALTER TABLE public.user_profiles DROP CONSTRAINT %I', c.conname);
    END LOOP;
END $$;

ALTER TABLE public.user_profiles ADD CONSTRAINT user_profiles_role_check
    CHECK (role IN ('propietario', 'administradora', 'superadmin', 'consulta'));

-- 2. ¿La sesión es de solo consulta (y está activa)? ----------------------------------
CREATE OR REPLACE FUNCTION public.auth_is_viewer()
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.user_profiles p
         WHERE p.id = auth.uid() AND p.is_active AND p.role = 'consulta');
$$;

REVOKE EXECUTE ON FUNCTION public.auth_is_viewer() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.auth_is_viewer() TO authenticated;

-- 3. Políticas de SOLO LECTURA --------------------------------------------------------
--    TO authenticated: las visitas sin sesión ni siquiera evalúan estas reglas.
DROP POLICY IF EXISTS "Consulta lee edificios" ON public.buildings;
CREATE POLICY "Consulta lee edificios" ON public.buildings
    FOR SELECT TO authenticated USING ((SELECT public.auth_is_viewer()));

DROP POLICY IF EXISTS "Consulta lee departamentos" ON public.units;
CREATE POLICY "Consulta lee departamentos" ON public.units
    FOR SELECT TO authenticated USING ((SELECT public.auth_is_viewer()));

DROP POLICY IF EXISTS "Consulta lee cuotas" ON public.maintenance_fees;
CREATE POLICY "Consulta lee cuotas" ON public.maintenance_fees
    FOR SELECT TO authenticated USING ((SELECT public.auth_is_viewer()));

DROP POLICY IF EXISTS "Consulta lee pagos" ON public.payments;
CREATE POLICY "Consulta lee pagos" ON public.payments
    FOR SELECT TO authenticated USING ((SELECT public.auth_is_viewer()));

DROP POLICY IF EXISTS "Consulta lee reglas de mora" ON public.interest_rules;
CREATE POLICY "Consulta lee reglas de mora" ON public.interest_rules
    FOR SELECT TO authenticated USING ((SELECT public.auth_is_viewer()));

DROP POLICY IF EXISTS "Consulta ve comprobantes de pago" ON storage.objects;
CREATE POLICY "Consulta ve comprobantes de pago" ON storage.objects
    FOR SELECT TO authenticated
    USING (bucket_id = 'comprobantes-pagos' AND (SELECT public.auth_is_viewer()));

-- 4. Nombre del titular (igual que en 011, más el rol consulta) ----------------------
CREATE OR REPLACE FUNCTION public.unit_titular_name(p_unit_id UUID)
RETURNS VARCHAR(200)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
    SELECT p.full_name::varchar(200)
      FROM public.user_units uu
      JOIN public.user_profiles p ON p.id = uu.user_id
     WHERE uu.unit_id = p_unit_id
       AND uu.relation = 'PROPIETARIO' AND uu.active AND p.is_active
       AND (public.auth_has_unit(p_unit_id)
            OR public.auth_is_viewer()
            OR public.auth_is_admin_of((SELECT u.building_id FROM public.units u WHERE u.id = p_unit_id)))
     ORDER BY uu.created_at, uu.id
     LIMIT 1;
$$;

-- 5. Contexto de sesión (igual que en 010, más 'is_viewer' y sus edificios) ----------
CREATE OR REPLACE FUNCTION public.get_my_context()
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
    SELECT jsonb_build_object(
        'user_id',       p.id,
        'full_name',     p.full_name,
        'username',      p.username,
        'role',          p.role,
        'is_superadmin', (p.role = 'superadmin'),
        'is_viewer',     (p.role = 'consulta'),
        'assignments', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'assignment_id',  uu.id,
                       'unit_id',        u.id,
                       'unit_code',      u.code,
                       'floor',          u.floor,
                       'building_id',    b.id,
                       'building_name',  b.name,
                       'building_code',  b.code,
                       'brand_color',    b.brand_color,
                       'relation',       uu.relation,
                       'can_view_fees',  uu.can_view_fees)
                   ORDER BY b.sort_order, b.name, u.code)
              FROM public.user_units uu
              JOIN public.units u ON u.id = uu.unit_id
              JOIN public.buildings b ON b.id = u.building_id AND b.is_active
             WHERE uu.user_id = p.id AND uu.active), '[]'::jsonb),
        'buildings', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id', b.id, 'name', b.name, 'code', b.code,
                       'is_active', b.is_active, 'brand_color', b.brand_color,
                       'total_units', b.total_units, 'total_floors', b.total_floors,
                       'city', b.city, 'address', b.address)
                   ORDER BY b.sort_order, b.name)
              FROM public.buildings b
             WHERE p.role IN ('superadmin', 'consulta')
                OR (p.role = 'administradora' AND b.id = p.building_id)), '[]'::jsonb)
    )
    FROM public.user_profiles p
    WHERE p.id = auth.uid() AND p.is_active;
$$;

COMMIT;

NOTIFY pgrst, 'reload schema';

-- ==============================================================================
-- COMPROBACIÓN (solo lectura). Resultado esperado: 6 | true | false | 0
-- ------------------------------------------------------------------------------
-- select (select count(*) from pg_policies where policyname like 'Consulta %') as politicas,
--        has_function_privilege('authenticated', 'public.auth_is_viewer()', 'EXECUTE') as con_sesion,
--        has_function_privilege('anon', 'public.auth_is_viewer()', 'EXECUTE') as sin_sesion,
--        (select count(*) from public.user_profiles where role = 'consulta') as cuentas_consulta;
--
-- ==============================================================================
-- CREAR LA CUENTA (después de la migración)
--   a) Supabase > Authentication > Users > Add user > Create new user
--      (correo y contraseña de la persona, con "Auto Confirm User" marcado).
--   b) Cambiar el CORREO y el NOMBRE y ejecutar. Solo INSERTA: si ese correo ya
--      tiene un perfil, no modifica nada (debe decir 1 fila insertada).
--
-- insert into public.user_profiles (id, building_id, role, full_name, email)
-- select u.id, null, 'consulta', 'NOMBRE APELLIDO', u.email
--   from auth.users u
--  where lower(u.email) = lower('correo@ejemplo.com')
--    and not exists (select 1 from public.user_profiles p where p.id = u.id)
-- returning full_name, email, role;
--
-- QUITAR EL ACCESO: Usuarios y Accesos > Desactivar.
--
-- VOLVER ATRÁS (si hiciera falta): eliminar las seis políticas "Consulta ...",
-- volver a ejecutar get_my_context() de 010 y unit_titular_name() de 011.
-- ==============================================================================
