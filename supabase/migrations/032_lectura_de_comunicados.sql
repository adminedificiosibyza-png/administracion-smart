-- ==============================================================================
-- 032 - LECTURA DE COMUNICADOS (contador de no leídos y "Leído por X de Y")
--
--  * Tabla announcement_reads: qué persona abrió qué comunicado y cuándo. Es por persona, no por
--    departamento. Cada persona solo ve sus propias lecturas; se escriben solo con las funciones.
--  * count_unread_announcements(edificio): cuántos comunicados publicados le faltan abrir.
--  * mark_announcement_read(comunicado) y mark_all_announcements_read(edificio).
--  * get_announcement_read_stats(edificio): para la administración, cuántas personas leyeron
--    cada comunicado, sobre el total de personas con departamento activo en el edificio.
--
-- No modifica los comunicados existentes. Idempotente.
-- ==============================================================================
BEGIN;

CREATE TABLE IF NOT EXISTS public.announcement_reads (
    announcement_id UUID NOT NULL REFERENCES public.announcements(id) ON DELETE CASCADE,
    user_id         UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    read_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (announcement_id, user_id)
);
CREATE INDEX IF NOT EXISTS idx_announcement_reads_user ON public.announcement_reads (user_id);

ALTER TABLE public.announcement_reads ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.announcement_reads TO authenticated;

DROP POLICY IF EXISTS "Persona ve sus lecturas" ON public.announcement_reads;
CREATE POLICY "Persona ve sus lecturas"
ON public.announcement_reads FOR SELECT USING (user_id = auth.uid());
-- (sin políticas de escritura: solo las funciones de abajo registran lecturas)

-- ¿La persona con sesión pertenece a ese edificio (tiene un departamento activo ahí)?
CREATE OR REPLACE FUNCTION public.auth_lives_in(p_building_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
    SELECT EXISTS (SELECT 1 FROM public.get_auth_user_profile() g
                    WHERE g.role = 'propietario' AND g.building_id = p_building_id);
$$;
REVOKE EXECUTE ON FUNCTION public.auth_lives_in(UUID) FROM PUBLIC, anon;

CREATE OR REPLACE FUNCTION public.count_unread_announcements(p_building_id UUID)
RETURNS INT
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
    SELECT CASE WHEN NOT public.auth_lives_in(p_building_id) THEN 0 ELSE (
        SELECT count(*)::int
          FROM public.announcements a
         WHERE a.building_id = p_building_id AND a.is_published
           AND NOT EXISTS (SELECT 1 FROM public.announcement_reads r
                            WHERE r.announcement_id = a.id AND r.user_id = auth.uid()))
    END;
$$;

CREATE OR REPLACE FUNCTION public.mark_announcement_read(p_announcement_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_building UUID;
BEGIN
    SELECT building_id INTO v_building FROM public.announcements
     WHERE id = p_announcement_id AND is_published;
    IF v_building IS NULL OR NOT public.auth_lives_in(v_building) THEN
        RETURN;   -- no es un comunicado visible para esta persona: no se registra nada
    END IF;
    INSERT INTO public.announcement_reads (announcement_id, user_id)
    VALUES (p_announcement_id, auth.uid())
    ON CONFLICT (announcement_id, user_id) DO NOTHING;
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_all_announcements_read(p_building_id UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_count INT;
BEGIN
    IF NOT public.auth_lives_in(p_building_id) THEN RETURN 0; END IF;
    INSERT INTO public.announcement_reads (announcement_id, user_id)
    SELECT a.id, auth.uid() FROM public.announcements a
     WHERE a.building_id = p_building_id AND a.is_published
    ON CONFLICT (announcement_id, user_id) DO NOTHING;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    RETURN v_count;
END;
$$;

-- Para la administración: lectores de cada comunicado / personas con departamento activo en el edificio
CREATE OR REPLACE FUNCTION public.get_announcement_read_stats(p_building_id UUID)
RETURNS TABLE (announcement_id UUID, readers INT, audience INT)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
    IF NOT public.auth_is_admin_of(p_building_id) THEN
        RAISE EXCEPTION 'Acceso denegado: solo la administración del edificio.';
    END IF;
    RETURN QUERY
    WITH aud AS (   -- (nombre distinto a la columna de salida, para evitar ambigüedades)
        SELECT DISTINCT uu.user_id
          FROM public.user_units uu
          JOIN public.units u ON u.id = uu.unit_id AND u.building_id = p_building_id
          JOIN public.user_profiles p ON p.id = uu.user_id AND p.is_active AND p.role <> 'superadmin'
         WHERE uu.active)
    SELECT a.id,
           (SELECT count(*)::int FROM public.announcement_reads r
             WHERE r.announcement_id = a.id AND r.user_id IN (SELECT aud.user_id FROM aud)),
           (SELECT count(*)::int FROM aud)
      FROM public.announcements a
     WHERE a.building_id = p_building_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.count_unread_announcements(UUID), public.mark_announcement_read(UUID),
                           public.mark_all_announcements_read(UUID), public.get_announcement_read_stats(UUID) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.count_unread_announcements(UUID), public.mark_announcement_read(UUID),
                           public.mark_all_announcements_read(UUID), public.get_announcement_read_stats(UUID) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';

-- ------------------------------------------------------------------------------
-- COMPROBACIÓN (solo lectura, ejecutar después): debe dar tabla = true, funciones = 4, anon_puede = false.
--   select (select to_regclass('public.announcement_reads') is not null) as tabla,
--          (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--            where n.nspname = 'public' and p.proname in ('count_unread_announcements', 'mark_announcement_read',
--                  'mark_all_announcements_read', 'get_announcement_read_stats')) as funciones,
--          has_function_privilege('anon', 'public.mark_announcement_read(uuid)', 'EXECUTE') as anon_puede;
--
-- ROLLBACK (solo si hiciera falta; NO ejecutar normalmente):
--   DROP FUNCTION IF EXISTS public.get_announcement_read_stats(UUID);
--   DROP FUNCTION IF EXISTS public.mark_all_announcements_read(UUID);
--   DROP FUNCTION IF EXISTS public.mark_announcement_read(UUID);
--   DROP FUNCTION IF EXISTS public.count_unread_announcements(UUID);
--   DROP FUNCTION IF EXISTS public.auth_lives_in(UUID);
--   DROP TABLE IF EXISTS public.announcement_reads;
-- ------------------------------------------------------------------------------
