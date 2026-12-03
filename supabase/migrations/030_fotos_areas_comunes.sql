-- ==============================================================================
-- 030 - FOTO DE LAS ÁREAS COMUNES (una por área)
--
--  * Espacio PRIVADO "areas-comunes": archivos <building_id>/<area_id>/<archivo>.
--    Las personas de un edificio ven solo las fotos de su edificio; solo su administración sube o borra.
--  * Columna common_areas.image_path y función set_common_area_image (asignar o quitar la foto).
--
-- No modifica áreas, reservas ni la función save_common_area. Idempotente.
-- ==============================================================================
BEGIN;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('areas-comunes', 'areas-comunes', FALSE, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO UPDATE
   SET public = FALSE, file_size_limit = 5242880,
       allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp'];

DROP POLICY IF EXISTS "Residentes ven fotos de areas de su edificio" ON storage.objects;
DROP POLICY IF EXISTS "Administracion gestiona fotos de areas" ON storage.objects;

CREATE POLICY "Residentes ven fotos de areas de su edificio"
ON storage.objects FOR SELECT USING (
    bucket_id = 'areas-comunes'
    AND auth.uid() IS NOT NULL
    AND (storage.foldername(name))[1] IN (SELECT g.building_id::text FROM public.get_auth_user_profile() g)
);

-- El CASE evita convertir a UUID las carpetas de otros espacios de archivos
CREATE POLICY "Administracion gestiona fotos de areas"
ON storage.objects FOR ALL USING (
    CASE WHEN bucket_id = 'areas-comunes'
         THEN public.auth_is_admin_of(((storage.foldername(name))[1])::uuid) ELSE FALSE END
) WITH CHECK (
    CASE WHEN bucket_id = 'areas-comunes'
         THEN public.auth_is_admin_of(((storage.foldername(name))[1])::uuid) ELSE FALSE END
);

ALTER TABLE public.common_areas ADD COLUMN IF NOT EXISTS image_path TEXT;

-- Asigna (o quita, con NULL) la foto de un área. Devuelve la ruta anterior para borrar ese archivo.
CREATE OR REPLACE FUNCTION public.set_common_area_image(p_area_id UUID, p_path TEXT)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_area  public.common_areas;
    v_path  TEXT := NULLIF(trim(COALESCE(p_path, '')), '');
    v_admin TEXT;
BEGIN
    SELECT * INTO v_area FROM public.common_areas WHERE id = p_area_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'El área común no existe.'; END IF;
    IF NOT public.auth_is_admin_of(v_area.building_id) THEN
        RAISE EXCEPTION 'Acceso denegado: solo la administración puede gestionar áreas comunes.';
    END IF;
    IF v_path IS NOT NULL AND (split_part(v_path, '/', 1) <> v_area.building_id::text
                               OR split_part(v_path, '/', 2) <> v_area.id::text) THEN
        RAISE EXCEPTION 'La foto no corresponde a esta área.';
    END IF;

    UPDATE public.common_areas SET image_path = v_path WHERE id = p_area_id;

    SELECT full_name INTO v_admin FROM public.user_profiles WHERE id = auth.uid();
    INSERT INTO public.audit_logs (building_id, action, description, performed_by)
    VALUES (v_area.building_id, 'EDITAR_AREA',
            format('%s la foto del área común %s', CASE WHEN v_path IS NULL THEN 'Quitó' ELSE 'Actualizó' END, v_area.name),
            COALESCE(v_admin, 'Administración'));

    RETURN v_area.image_path;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.set_common_area_image(UUID, TEXT) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.set_common_area_image(UUID, TEXT) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';

-- ------------------------------------------------------------------------------
-- COMPROBACIÓN (solo lectura, ejecutar después): debe dar espacio_privado = true, politicas = 2,
-- columna = 1 y funcion_ok = true.
--   select (select not public from storage.buckets where id = 'areas-comunes') as espacio_privado,
--          (select count(*) from pg_policies where schemaname = 'storage' and tablename = 'objects'
--             and policyname in ('Residentes ven fotos de areas de su edificio','Administracion gestiona fotos de areas')) as politicas,
--          (select count(*) from information_schema.columns where table_schema = 'public'
--             and table_name = 'common_areas' and column_name = 'image_path') as columna,
--          has_function_privilege('authenticated', 'public.set_common_area_image(uuid,text)', 'EXECUTE') as funcion_ok;
--
-- ROLLBACK (solo si hiciera falta; NO ejecutar normalmente):
--   DROP FUNCTION IF EXISTS public.set_common_area_image(UUID, TEXT);
--   DROP POLICY IF EXISTS "Residentes ven fotos de areas de su edificio" ON storage.objects;
--   DROP POLICY IF EXISTS "Administracion gestiona fotos de areas" ON storage.objects;
--   ALTER TABLE public.common_areas DROP COLUMN IF EXISTS image_path;
--   (El espacio "areas-comunes" se borra desde Storage, una vez vacío.)
-- ------------------------------------------------------------------------------
