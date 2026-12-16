# Авито · Связи и ключи

PK — первичный ключ, FK — внешний ключ, UK — уникальное поле. Составные ограничения перечислены под схемой.

```mermaid
erDiagram
    users {
        bigint id PK
        text role
    }
    profiles {
        bigint user_id PK, FK
        text display_name
        text email UK
    }
    categories {
        integer id PK
        text name UK
    }
    category_attributes {
        integer category_id PK, FK
        text code PK
        text value_type
        boolean required
        numeric min_value
        numeric max_value
    }
    listings {
        bigint id PK
        bigint owner_id FK
        integer category_id FK
        text city
        numeric latitude
        numeric longitude
        text title
        text description
        bigint price_kopecks
        jsonb attributes
        text[] photo_keys
        text status
        timestamptz status_since
    }
    favorites {
        bigint user_id PK, FK
        bigint listing_id PK, FK
        timestamptz added_at
    }
    status_history {
        bigint id PK
        bigint listing_id FK
        bigint actor_id FK
        text status
        text reason
        timestamptz changed_at
    }
    messages {
        bigint id PK
        bigint listing_id FK
        bigint sender_id FK
        bigint recipient_id FK
        text body
        timestamptz sent_at
    }
    reports {
        bigint id PK
        bigint listing_id FK
        bigint author_id FK
        text reason
        timestamptz created_at
        bigint moderator_id FK
        boolean upheld
        timestamptz resolved_at
    }
    reviews {
        bigint listing_id PK, FK
        bigint author_id PK, FK
        smallint rating
        text body
    }
    promotions {
        text payment_id PK
        bigint listing_id FK
        bigint amount_kopecks
        timestamptz starts_at
        timestamptz ends_at
    }
    listing_stats {
        bigint listing_id PK, FK
        bigint views
        bigint contacts
    }
    users ||--o| profiles : "user_id"
    categories ||--o{ category_attributes : "category_id"
    users ||--o{ listings : "owner_id"
    categories ||--o{ listings : "category_id"
    users ||--o{ favorites : "user_id"
    listings ||--o{ favorites : "listing_id"
    listings ||--o{ status_history : "listing_id"
    users ||--o{ status_history : "actor_id"
    listings |o--o{ messages : "listing_id"
    users ||--o{ messages : "sender_id"
    users ||--o{ messages : "recipient_id"
    listings ||--o{ reports : "listing_id"
    users ||--o{ reports : "author_id"
    users |o--o{ reports : "moderator_id"
    listings ||--o{ reviews : "listing_id"
    users ||--o{ reviews : "author_id"
    listings |o--o{ promotions : "listing_id"
    listings ||--o| listing_stats : "listing_id"
```

Составные первичные ключи задают уникальность атрибута в категории, записи в избранном и отзыва автора об объявлении. Поля и проверки приведены в [schema.sql](schema.sql).
