-- Apply after supabase-profile-privacy-media-migration.sql.
-- Ensures profile/post/comment reads remain subject to account privacy and
-- allows photo posts to retain an empty caption without removing their media.

BEGIN;

DO $$
BEGIN
    IF to_regclass('public.profiles') IS NULL
       OR to_regclass('public.posts') IS NULL
       OR to_regclass('public.comments') IS NULL
       OR to_regclass('public.follows') IS NULL THEN
        RAISE EXCEPTION 'Apply the Coucou profile, social, posts, and media migrations before this migration.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.coucou_can_view_profile(p_profile_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles AS profile
        WHERE profile.id = p_profile_id
          AND (
              NOT profile.is_private
              OR profile.id = auth.uid()
              OR EXISTS (
                  SELECT 1
                  FROM public.follows AS relation
                  WHERE relation.follower_id = auth.uid()
                    AND relation.following_id = profile.id
              )
          )
    );
$function$;

GRANT EXECUTE ON FUNCTION public.coucou_can_view_profile(uuid) TO anon, authenticated;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.posts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.comments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Coucou profile visibility" ON public.profiles;
CREATE POLICY "Coucou profile visibility"
    ON public.profiles AS RESTRICTIVE
    FOR SELECT TO anon, authenticated
    USING (public.coucou_can_view_profile(id));

DROP POLICY IF EXISTS "Coucou post visibility" ON public.posts;
CREATE POLICY "Coucou post visibility"
    ON public.posts AS RESTRICTIVE
    FOR SELECT TO anon, authenticated
    USING (public.coucou_can_view_profile(author_id));

DROP POLICY IF EXISTS "Coucou comment visibility" ON public.comments;
CREATE POLICY "Coucou comment visibility"
    ON public.comments AS RESTRICTIVE
    FOR SELECT TO anon, authenticated
    USING (
        EXISTS (
            SELECT 1
            FROM public.posts AS post
            WHERE post.id = comments.post_id
              AND public.coucou_can_view_profile(post.author_id)
        )
    );

DO $$
DECLARE
    existing_check record;
BEGIN
    FOR existing_check IN
        SELECT constraint_row.conname, pg_get_constraintdef(constraint_row.oid) AS definition
        FROM pg_constraint AS constraint_row
        WHERE constraint_row.conrelid = 'public.posts'::regclass
          AND constraint_row.contype = 'c'
    LOOP
        IF replace(lower(existing_check.definition), ' ', '')
            LIKE '%char_length(btrim(text))>0%'
           AND replace(lower(existing_check.definition), ' ', '')
            NOT LIKE '%cardinality(image_paths)%' THEN
            EXECUTE format(
                'ALTER TABLE public.posts DROP CONSTRAINT %I',
                existing_check.conname
            );
        END IF;
    END LOOP;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint AS constraint_row
        WHERE constraint_row.conrelid = 'public.posts'::regclass
          AND constraint_row.conname = 'posts_text_or_media_check'
    ) THEN
        ALTER TABLE public.posts
            ADD CONSTRAINT posts_text_or_media_check
            CHECK (
                char_length(btrim(text)) > 0
                OR cardinality(image_paths) > 0
            ) NOT VALID;
    END IF;
END;
$$;

COMMIT;
