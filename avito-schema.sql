BEGIN;

CREATE TABLE account (
    account_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    display_name text NOT NULL CHECK (btrim(display_name) <> ''),
    can_moderate boolean NOT NULL DEFAULT false
);

CREATE TABLE category (
    category_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name text NOT NULL UNIQUE CHECK (btrim(name) <> '')
);

CREATE TABLE attribute_definition (
    category_id bigint NOT NULL REFERENCES category,
    attribute_code text NOT NULL CHECK (btrim(attribute_code) <> ''),
    label text NOT NULL CHECK (btrim(label) <> ''),
    data_type text NOT NULL CHECK (data_type IN ('numeric', 'text', 'boolean')),
    is_required boolean NOT NULL DEFAULT false,
    min_value numeric,
    max_value numeric,
    allowed_values text[],
    PRIMARY KEY (category_id, attribute_code),
    UNIQUE (category_id, attribute_code, data_type),
    CHECK (data_type = 'numeric' OR (min_value IS NULL AND max_value IS NULL)),
    CHECK (min_value IS NULL OR max_value IS NULL OR min_value <= max_value),
    CHECK (allowed_values IS NULL OR (
        data_type = 'text'
        AND cardinality(allowed_values) > 0
        AND array_position(allowed_values, NULL::text) IS NULL
    ))
);

CREATE TABLE listing (
    listing_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    seller_id bigint REFERENCES account ON DELETE SET NULL,
    category_id bigint NOT NULL REFERENCES category,
    title text NOT NULL CHECK (btrim(title) <> ''),
    description text,
    price_kopecks bigint CHECK (price_kopecks >= 0),
    latitude numeric(8,6) CHECK (latitude BETWEEN -90 AND 90),
    longitude numeric(9,6) CHECK (longitude BETWEEN -180 AND 180),
    status text NOT NULL DEFAULT 'draft'
        CHECK (status IN ('draft', 'pending', 'published', 'rejected', 'archived')),
    created_at timestamptz NOT NULL DEFAULT now(),
    published_at timestamptz,
    archived_at timestamptz,
    archived_reason text CHECK (archived_reason IN ('sold', 'withdrawn')),
    UNIQUE (listing_id, category_id),
    CHECK ((latitude IS NULL) = (longitude IS NULL)),
    CHECK (status = 'draft' OR status = 'archived' OR (
        seller_id IS NOT NULL AND description IS NOT NULL AND btrim(description) <> ''
        AND price_kopecks IS NOT NULL AND latitude IS NOT NULL
    )),
    CHECK ((status IN ('published', 'archived')) = (published_at IS NOT NULL)),
    CHECK ((status = 'archived') = (archived_at IS NOT NULL)),
    CHECK ((status = 'archived') = (archived_reason IS NOT NULL)),
    CHECK (published_at IS NULL OR published_at >= created_at),
    CHECK (archived_at IS NULL OR archived_at >= published_at)
);

CREATE TABLE listing_attribute (
    listing_id bigint NOT NULL,
    category_id bigint NOT NULL,
    attribute_code text NOT NULL,
    data_type text NOT NULL,
    numeric_value numeric,
    text_value text,
    boolean_value boolean,
    PRIMARY KEY (listing_id, attribute_code),
    FOREIGN KEY (listing_id, category_id) REFERENCES listing (listing_id, category_id) ON DELETE CASCADE,
    FOREIGN KEY (category_id, attribute_code, data_type)
        REFERENCES attribute_definition (category_id, attribute_code, data_type),
    CHECK (num_nonnulls(numeric_value, text_value, boolean_value) = 1),
    CHECK (
        (data_type = 'numeric' AND numeric_value IS NOT NULL)
        OR (data_type = 'text' AND text_value IS NOT NULL AND btrim(text_value) <> '')
        OR (data_type = 'boolean' AND boolean_value IS NOT NULL)
    )
);

CREATE TABLE listing_photo (
    photo_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    listing_id bigint NOT NULL REFERENCES listing ON DELETE CASCADE,
    object_key text NOT NULL CHECK (btrim(object_key) <> ''),
    position integer NOT NULL CHECK (position >= 1),
    UNIQUE (listing_id, position)
);

CREATE TABLE moderation_submission (
    submission_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    listing_id bigint NOT NULL REFERENCES listing ON DELETE CASCADE,
    submitted_at timestamptz NOT NULL DEFAULT now(),
    decision text CHECK (decision IN ('approved', 'rejected')),
    moderator_id bigint REFERENCES account ON DELETE SET NULL,
    decided_at timestamptz,
    rejection_reason text,
    UNIQUE (listing_id, submission_id),
    CHECK ((decision IS NULL) = (decided_at IS NULL)),
    CHECK (decided_at IS NULL OR decided_at >= submitted_at),
    CHECK (decision IS NOT NULL OR moderator_id IS NULL),
    CHECK (
        (decision IS NOT DISTINCT FROM 'rejected'
            AND rejection_reason IS NOT NULL AND btrim(rejection_reason) <> '')
        OR (decision IS DISTINCT FROM 'rejected' AND rejection_reason IS NULL)
    )
);

CREATE UNIQUE INDEX moderation_one_open_submission
    ON moderation_submission (listing_id)
    WHERE decision IS NULL;

CREATE TABLE listing_status_history (
    event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    listing_id bigint NOT NULL REFERENCES listing ON DELETE CASCADE,
    actor_id bigint REFERENCES account ON DELETE SET NULL,
    submission_id bigint,
    from_status text NOT NULL,
    to_status text NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (listing_id, submission_id)
        REFERENCES moderation_submission (listing_id, submission_id) ON DELETE CASCADE,
    CHECK ((from_status, to_status) IN (
        ('draft', 'pending'), ('pending', 'published'), ('pending', 'rejected'),
        ('rejected', 'draft'), ('published', 'archived')
    )),
    CHECK ((submission_id IS NOT NULL) = (from_status = 'pending' OR to_status = 'pending'))
);

CREATE TABLE favorite (
    buyer_id bigint NOT NULL REFERENCES account ON DELETE CASCADE,
    listing_id bigint NOT NULL REFERENCES listing ON DELETE CASCADE,
    added_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (buyer_id, listing_id)
);

COMMIT;
