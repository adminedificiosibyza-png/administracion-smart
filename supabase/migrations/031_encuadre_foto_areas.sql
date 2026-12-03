-- ==============================================================================
-- 031 - ENCUADRE DE LA FOTO DE LAS ÁREAS COMUNES
--
-- La administración elige qué parte de la foto se ve en la portada (arrastrándola al subirla).
-- Se guarda como un punto de enfoque (x, y) en porcentaje: 50/50 = centro. La foto no se recorta
-- ni se modifica: el sistema la muestra desde ese punto, en computador y en celular.
--
-- Requiere la migración 030. No modifica áreas existentes (quedan con el enfoque de siempre: 50 / 40).
-- Idempotente.
-- ==============================================================================
BEGIN;

ALTER TABLE public.common_areas
    ADD COLUMN IF NOT EXISTS image_focus_x SMALLINT NOT NULL DEFAULT 50,
    ADD COLUMN IF NOT EXISTS image_focus_y SMALLINT NOT NULL DEFAULT 40;

ALTER TABLE public.common_areas DROP CONSTRAINT IF EXISTS common_areas_image_focus_check;
ALTER TABLE public.common_areas ADD CONSTRAINT common_areas_image_focus_check
    CHECK (image_focus_x BETWEEN 0 AND 100 AND image_focus_y BETWEEN 0 AND 100);

CREATE OR REPLACE FUNCTION public.set_common_area_focus(p_area_id UUID, p_x INT, p_y INT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_building UUID;
BEGIN
    SELECT building_id INTO v_building FROM public.common_areas WHERE id = p_area_id;
    IF v_building IS NULL THEN RAISE EXCEPTION 'El área común no existe.'; END IF;
    IF NOT public.auth_is_admin_of(v_building) THEN
        RAISE EXCEPTION 'Acceso denegado: solo la administración puede gestionar áreas comunes.';
    END IF;
    UPDATE public.common_areas
       SET image_focus_x = GREATEST(0, LEAST(100, COALESCE(p_x, 50))),
           image_focus_y = GREATEST(0, LEAST(100, COALESCE(p_y, 40)))
     WHERE id = p_area_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.set_common_area_focus(UUID, INT, INT) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.set_common_area_focus(UUID, INT, INT) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';

-- ------------------------------------------------------------------------------
-- COMPROBACIÓN (solo lectura, ejecutar después): debe dar columnas = 2 y funcion_ok = true.
--   select (select count(*) from information_schema.columns where table_schema = 'public'
--             and table_name = 'common_areas' and column_name in ('image_focus_x', 'image_focus_y')) as columnas,
--          has_function_privilege('authenticated', 'public.set_common_area_focus(uuid,int,int)', 'EXECUTE') as funcion_ok;
--
-- ROLLBACK (solo si hiciera falta; NO ejecutar normalmente):
--   DROP FUNCTION IF EXISTS public.set_common_area_focus(UUID, INT, INT);
--   ALTER TABLE public.common_areas DROP CONSTRAINT IF EXISTS common_areas_image_focus_check;
--   ALTER TABLE public.common_areas DROP COLUMN IF EXISTS image_focus_x, DROP COLUMN IF EXISTS image_focus_y;
-- ------------------------------------------------------------------------------
