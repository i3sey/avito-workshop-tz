BEGIN;

CREATE TABLE users (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    role text NOT NULL DEFAULT 'user' CHECK (role IN ('user', 'moderator'))
);

CREATE TABLE profiles (
    user_id bigint PRIMARY KEY REFERENCES users,
    display_name text NOT NULL,
    email text NOT NULL UNIQUE
);

CREATE TABLE categories (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name text NOT NULL UNIQUE
);

CREATE TABLE category_attributes (
    category_id integer REFERENCES categories,
    code text,
    value_type text NOT NULL CHECK (value_type IN ('string', 'number', 'integer', 'boolean')),
    required boolean NOT NULL DEFAULT false,
    min_value numeric,
    max_value numeric,
    PRIMARY KEY (category_id, code),
    CHECK (value_type IN ('number', 'integer') OR (min_value IS NULL AND max_value IS NULL)),
    CHECK (min_value <= max_value)
);

CREATE TABLE listings (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    owner_id bigint NOT NULL REFERENCES users,
    category_id integer NOT NULL REFERENCES categories,
    city text NOT NULL,
    latitude numeric(8,6) NOT NULL CHECK (latitude BETWEEN -90 AND 90),
    longitude numeric(9,6) NOT NULL CHECK (longitude BETWEEN -180 AND 180),
    title text NOT NULL CHECK (btrim(title) <> ''),
    description text NOT NULL DEFAULT '',
    price_kopecks bigint NOT NULL CHECK (price_kopecks >= 0),
    attributes jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(attributes) = 'object'),
    photo_keys text[] NOT NULL DEFAULT '{}'
        CHECK (cardinality(photo_keys) = 0 OR
               (array_ndims(photo_keys) = 1 AND array_lower(photo_keys, 1) = 1
                AND array_position(photo_keys, NULL) IS NULL
                AND NOT ('' = ANY(photo_keys)))),
    status text NOT NULL DEFAULT 'draft'
        CHECK (status IN ('draft','pending','published','rejected','sold','withdrawn','archived')),
    status_since timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE favorites (
    user_id bigint REFERENCES users,
    listing_id bigint REFERENCES listings ON DELETE CASCADE,
    added_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, listing_id)
);

CREATE TABLE status_history (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    listing_id bigint NOT NULL REFERENCES listings ON DELETE CASCADE,
    actor_id bigint NOT NULL REFERENCES users,
    status text NOT NULL CHECK (status IN ('draft','pending','published','rejected','sold','withdrawn','archived')),
    reason text,
    changed_at timestamptz NOT NULL,
    CHECK (CASE WHEN status = 'rejected' THEN coalesce(btrim(reason), '') <> ''
                ELSE reason IS NULL END)
);

-- Диалог определяют объявление и собеседник владельца.
CREATE TABLE messages (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    listing_id bigint REFERENCES listings ON DELETE SET NULL,
    sender_id bigint NOT NULL REFERENCES users,
    recipient_id bigint NOT NULL REFERENCES users,
    body text NOT NULL CHECK (btrim(body) <> ''),
    sent_at timestamptz NOT NULL DEFAULT now(),
    CHECK (sender_id <> recipient_id)
);

CREATE TABLE reports (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    listing_id bigint NOT NULL REFERENCES listings ON DELETE CASCADE,
    author_id bigint NOT NULL REFERENCES users,
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    created_at timestamptz NOT NULL DEFAULT now(),
    moderator_id bigint REFERENCES users,
    upheld boolean,
    resolved_at timestamptz,
    CHECK (num_nonnulls(moderator_id, upheld, resolved_at) IN (0, 3)),
    CHECK (author_id <> moderator_id)
);

CREATE TABLE reviews (
    listing_id bigint REFERENCES listings ON DELETE CASCADE,
    author_id bigint REFERENCES users,
    rating smallint NOT NULL CHECK (rating BETWEEN 1 AND 5),
    body text NOT NULL DEFAULT '',
    PRIMARY KEY (listing_id, author_id)
);

-- Одна подтверждённая оплата даёт один период продвижения.
CREATE TABLE promotions (
    payment_id text PRIMARY KEY,
    listing_id bigint REFERENCES listings ON DELETE SET NULL,
    amount_kopecks bigint NOT NULL CHECK (amount_kopecks > 0),
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL CHECK (ends_at > starts_at)
);

CREATE TABLE listing_stats (
    listing_id bigint PRIMARY KEY REFERENCES listings ON DELETE CASCADE,
    views bigint NOT NULL DEFAULT 0 CHECK (views >= 0),
    contacts bigint NOT NULL DEFAULT 0 CHECK (contacts >= 0)
);

-- AP-3. Пропущенные поля и строки не участвуют в числовом поиске.
CREATE FUNCTION numeric_attribute(attrs jsonb, code text) RETURNS numeric
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS $$
    SELECT CASE WHEN jsonb_typeof(attrs -> code) = 'number'
                THEN (attrs -> code)::numeric END
$$;

CREATE INDEX listings_floors_total ON listings
    (category_id, numeric_attribute(attributes, 'floors_total'), id)
    WHERE status = 'published' AND numeric_attribute(attributes, 'floors_total') IS NOT NULL;

CREATE INDEX listings_catalog ON listings (category_id, city, price_kopecks, id)
    WHERE status = 'published';
CREATE INDEX listings_queue ON listings (status_since, id) WHERE status = 'pending';
CREATE INDEX favorites_recent ON favorites (user_id, added_at DESC, listing_id DESC);

-- Выборка зависимых данных по объявлению и очистка архива.
CREATE INDEX favorites_listing ON favorites (listing_id);
CREATE INDEX history_listing ON status_history (listing_id, id);
CREATE INDEX messages_dialog ON messages (listing_id, sender_id, recipient_id, sent_at DESC);
CREATE INDEX reports_listing ON reports (listing_id);
CREATE INDEX promotions_listing ON promotions (listing_id, ends_at);
CREATE INDEX listings_archive ON listings (status_since) WHERE status = 'archived';

-- AP-1. Черновик может быть неполным до отправки на проверку.
CREATE FUNCTION validate_attributes(category integer, attrs jsonb) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    rule category_attributes%ROWTYPE;
    n numeric;
BEGIN
    IF EXISTS (
        SELECT FROM jsonb_object_keys(attrs) k
        WHERE NOT EXISTS (SELECT FROM category_attributes
                          WHERE category_id = category AND code = k)
    ) THEN
        RAISE EXCEPTION 'Неизвестный атрибут категории';
    END IF;
    FOR rule IN SELECT * FROM category_attributes WHERE category_id = category LOOP
        IF NOT (attrs ? rule.code) THEN
            IF rule.required THEN RAISE EXCEPTION 'Заполните поле %', rule.code; END IF;
        ELSIF rule.value_type IN ('integer', 'number') THEN
            n := numeric_attribute(attrs, rule.code);
            IF n IS NULL OR (rule.value_type = 'integer' AND n <> trunc(n))
               OR n < rule.min_value OR n > rule.max_value THEN
                RAISE EXCEPTION 'Недопустимое числовое значение поля %', rule.code;
            END IF;
        ELSIF jsonb_typeof(attrs -> rule.code) <> rule.value_type THEN
            RAISE EXCEPTION 'Неверный тип поля %', rule.code;
        END IF;
    END LOOP;
    IF numeric_attribute(attrs, 'floor') > numeric_attribute(attrs, 'floors_total') THEN
        RAISE EXCEPTION 'Этаж квартиры выше этажности дома';
    END IF;
END $$;

-- Сервер задаёт app.user_id внутри транзакции после аутентификации.
CREATE FUNCTION check_listing() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    actor bigint := current_setting('app.user_id')::bigint;
    actor_role text;
BEGIN
    SELECT role INTO STRICT actor_role FROM users WHERE id = actor FOR SHARE;
    IF TG_OP = 'INSERT' THEN
        IF actor_role <> 'user' OR NEW.owner_id <> actor OR NEW.status <> 'draft' THEN
            RAISE EXCEPTION 'Можно создать только свой черновик';
        END IF;
    ELSE
        IF NEW.id <> OLD.id OR NEW.owner_id <> OLD.owner_id THEN
            RAISE EXCEPTION 'Нельзя менять идентификатор или владельца';
        END IF;
        IF OLD.status IN ('draft','rejected','withdrawn') AND actor_role = 'user' AND actor = OLD.owner_id THEN
            IF NEW.status = OLD.status THEN
                NEW.status_since := OLD.status_since;
                RETURN NEW;
            END IF;
            IF NEW.status = 'pending' THEN
                PERFORM validate_attributes(NEW.category_id, NEW.attributes);
            END IF;
            IF NEW.status NOT IN ('pending','archived') THEN
                RAISE EXCEPTION 'Недопустимый переход из редактируемого состояния';
            END IF;
        ELSE
            -- После отправки нельзя подменить содержимое вместе со статусом.
            IF (to_jsonb(NEW) - 'status') <> (to_jsonb(OLD) - 'status') THEN
                RAISE EXCEPTION 'Содержимое объявления закрыто для редактирования';
            END IF;
            IF NOT ((actor_role = 'moderator' AND actor <> OLD.owner_id
               AND ((OLD.status = 'pending' AND NEW.status IN ('published','rejected'))
                 OR (OLD.status = 'published' AND NEW.status = 'rejected'))) OR
               (actor_role = 'user' AND actor = OLD.owner_id AND
               ((OLD.status = 'published' AND NEW.status IN ('sold','withdrawn','archived'))
                OR (OLD.status = 'sold' AND NEW.status = 'archived')))) THEN
                RAISE EXCEPTION 'Переход запрещён для этой роли или статуса';
            END IF;
        END IF;
    END IF;
    NEW.status_since := clock_timestamp();
    RETURN NEW;
END $$;

CREATE FUNCTION log_status() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' OR OLD.status <> NEW.status THEN
        INSERT INTO status_history (listing_id, actor_id, status, reason, changed_at)
        VALUES (NEW.id, current_setting('app.user_id')::bigint, NEW.status,
                CASE WHEN NEW.status = 'rejected' THEN current_setting('app.rejection_reason', true) END,
                NEW.status_since);
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER log_status AFTER INSERT OR UPDATE ON listings
    FOR EACH ROW EXECUTE FUNCTION log_status();

CREATE TRIGGER check_listing BEFORE INSERT OR UPDATE ON listings
    FOR EACH ROW EXECUTE FUNCTION check_listing();

CREATE FUNCTION check_favorite() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    actor bigint := nullif(current_setting('app.user_id', true),'')::bigint;
BEGIN
    IF TG_OP = 'DELETE' AND NOT EXISTS (SELECT FROM listings WHERE id = OLD.listing_id) THEN
        RETURN OLD; -- каскадная очистка архива
    END IF;
    IF NOT EXISTS (SELECT FROM users WHERE id = actor AND role = 'user')
       OR (TG_OP = 'DELETE' AND OLD.user_id <> actor)
       OR (TG_OP = 'INSERT' AND NEW.user_id <> actor)
       OR TG_OP = 'UPDATE' THEN
        RAISE EXCEPTION 'Можно менять только своё избранное';
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    PERFORM FROM listings WHERE id = NEW.listing_id AND status = 'published' FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Объявление недоступно'; END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER check_favorite BEFORE INSERT OR UPDATE OR DELETE ON favorites
    FOR EACH ROW EXECUTE FUNCTION check_favorite();

-- Проверки действий, доступных через сервер приложения.
CREATE FUNCTION check_action() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    actor bigint := current_setting('app.user_id')::bigint;
    actor_role text;
    owner bigint;
BEGIN
    SELECT role INTO STRICT actor_role FROM users WHERE id = actor FOR SHARE;
    SELECT owner_id INTO STRICT owner FROM listings WHERE id = NEW.listing_id FOR SHARE;
    IF TG_TABLE_NAME = 'reports' AND TG_OP = 'UPDATE' THEN
        IF actor_role <> 'moderator' OR actor = owner OR NEW.moderator_id IS DISTINCT FROM actor
           OR OLD.resolved_at IS NOT NULL OR NEW.listing_id <> OLD.listing_id
           OR NEW.author_id <> OLD.author_id OR NEW.reason <> OLD.reason
           OR NEW.id <> OLD.id OR NEW.created_at <> OLD.created_at THEN
            RAISE EXCEPTION 'Недопустимое решение по жалобе';
        END IF;
        NEW.resolved_at := clock_timestamp();
        RETURN NEW;
    END IF;
    IF actor_role <> 'user' THEN RAISE EXCEPTION 'Требуется обычный пользователь'; END IF;
    IF TG_TABLE_NAME = 'messages' THEN
        IF NEW.sender_id <> actor OR owner NOT IN (actor, NEW.recipient_id)
           OR NOT EXISTS (SELECT FROM users WHERE id = NEW.recipient_id AND role = 'user') THEN
            RAISE EXCEPTION 'Неверные участники переписки';
        END IF;
    ELSIF TG_TABLE_NAME = 'promotions' THEN
        IF actor <> owner OR NOT EXISTS (
            SELECT FROM listings WHERE id = NEW.listing_id AND status = 'published'
        ) THEN RAISE EXCEPTION 'Продвигать можно только своё опубликованное объявление'; END IF;
    ELSE
        IF NEW.author_id <> actor OR actor = owner THEN RAISE EXCEPTION 'Недопустимый автор'; END IF;
        IF TG_TABLE_NAME = 'reports' THEN
            IF NEW.moderator_id IS NOT NULL THEN RAISE EXCEPTION 'Новая жалоба должна быть открыта'; END IF;
        END IF;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER check_report BEFORE INSERT OR UPDATE ON reports
    FOR EACH ROW EXECUTE FUNCTION check_action();
CREATE TRIGGER check_review BEFORE INSERT ON reviews
    FOR EACH ROW EXECUTE FUNCTION check_action();
CREATE TRIGGER check_message BEFORE INSERT ON messages
    FOR EACH ROW EXECUTE FUNCTION check_action();
CREATE TRIGGER check_promotion BEFORE INSERT ON promotions
    FOR EACH ROW EXECUTE FUNCTION check_action();

COMMIT;
