# Авито · Модель данных ядра объявлений

Модель покрывает сценарии и операции из [аналитики](avito-analysis.md). Для рабочего варианта выбран PostgreSQL. [DDL](avito-schema.sql) создаёт девять таблиц с ключами и ограничениями в пустой базе. Сравнение СУБД, три индекса под нагрузку и реализация поиска относятся к архитектурному и физическому дизайну.

## ER-диаграмма

```mermaid
erDiagram
    ACCOUNT |o--o{ LISTING : "владеет, пока сохранён аккаунт"
    ACCOUNT |o--o{ MODERATION_SUBMISSION : "принимает решение"
    ACCOUNT |o--o{ LISTING_STATUS_HISTORY : "выполняет переход"
    ACCOUNT ||--o{ FAVORITE : "сохраняет"
    CATEGORY ||--o{ LISTING : "классифицирует"
    CATEGORY ||--o{ ATTRIBUTE_DEFINITION : "определяет поля"
    LISTING ||--o{ LISTING_ATTRIBUTE : "содержит значения"
    ATTRIBUTE_DEFINITION ||--o{ LISTING_ATTRIBUTE : "задаёт тип"
    LISTING ||--o{ LISTING_PHOTO : "содержит фото"
    LISTING ||--o{ MODERATION_SUBMISSION : "проходит проверку"
    LISTING ||--o{ LISTING_STATUS_HISTORY : "имеет историю"
    MODERATION_SUBMISSION |o--o{ LISTING_STATUS_HISTORY : "связывает переходы проверки"
    LISTING ||--o{ FAVORITE : "сохраняется покупателями"

    ACCOUNT {
        bigint account_id PK
        text display_name
        boolean can_moderate
    }
    CATEGORY {
        bigint category_id PK
        text name UK
    }
    ATTRIBUTE_DEFINITION {
        bigint category_id PK, FK
        text attribute_code PK
        text data_type
        boolean is_required
        numeric min_value
        numeric max_value
        text_array allowed_values
    }
    LISTING {
        bigint listing_id PK
        bigint seller_id FK
        bigint category_id FK
        text title
        text description
        bigint price_kopecks
        numeric latitude
        numeric longitude
        text status
        timestamptz created_at
        timestamptz published_at
        timestamptz archived_at
        text archived_reason
    }
    LISTING_ATTRIBUTE {
        bigint listing_id PK, FK
        text attribute_code PK, FK
        bigint category_id FK
        text data_type FK
        numeric numeric_value
        text text_value
        boolean boolean_value
    }
    LISTING_PHOTO {
        bigint photo_id PK
        bigint listing_id FK
        text object_key
        integer position
    }
    MODERATION_SUBMISSION {
        bigint submission_id PK
        bigint listing_id FK
        timestamptz submitted_at
        text decision
        bigint moderator_id FK
        timestamptz decided_at
        text rejection_reason
    }
    LISTING_STATUS_HISTORY {
        bigint event_id PK
        bigint listing_id FK
        bigint actor_id FK
        bigint submission_id FK
        text from_status
        text to_status
        timestamptz changed_at
    }
    FAVORITE {
        bigint buyer_id PK, FK
        bigint listing_id PK, FK
        timestamptz added_at
    }
```

## Ключи и правила хранения

- Объявления, аккаунты, фото, отправки и события имеют стабильные числовые идентификаторы. Пара `buyer_id, listing_id` в избранном и пара `listing_id, attribute_code` в значениях атрибутов задают уникальность самих связей.
- `price_kopecks` — целое число копеек. Для ядра принято допущение об одной валюте, RUB. Черновик может быть неполным. Фото упорядочены полем `position`, в БД лежит ключ файла. Координаты хранятся парой с проверкой диапазонов.
- Составные внешние ключи `listing_attribute` сверяют категорию объявления, определение поля и тип значения. Например, у телефона могут быть `memory_gb` с числом 128 и `color` со значением «чёрный». У квартиры — `area_m2` со значением 47,5 и `floor` со значением 7. При отправке сервис дополнительно проверяет обязательные поля, диапазоны, списки допустимых значений и наличие фото. При смене категории у черновика сервис в одной операции удаляет старые значения и записывает поля новой категории.
- Каждая отправка на модерацию имеет свой идентификатор. У объявления может быть только одна открытая отправка. Повторная отправка после отказа создаёт новую строку. Ссылка из истории на отправку проверяется вместе с ID объявления.
- Модератор, владелец, покупатель и другие участники идентифицируются через `account`. Один пользователь может и покупать, и продавать. Право принять решение проверяет сервис по `can_moderate`.

## Жизненный цикл и история

```mermaid
stateDiagram-v2
    state "Черновик" as Draft
    state "На проверке" as Pending
    state "Опубликовано" as Published
    state "Отклонено" as Rejected
    state "Архив" as Archived

    [*] --> Draft
    Draft --> Pending: продавец отправляет
    Pending --> Published: модератор одобряет
    Pending --> Rejected: модератор отклоняет с причиной
    Rejected --> Draft: продавец исправляет
    Published --> Archived: продавец продал или снял
```

При смене состояния сервис блокирует строку объявления, проверяет владельца или права модератора, фактическое состояние и актуальную отправку, затем в одной транзакции обновляет объявление и записывает переход. При принятии решения в этой же транзакции обновляется отправка. Повтор прежнего решения возвращает сохранённый результат. Противоположное решение после завершения отправки отклоняется. DDL ограничивает допустимые значения и пары состояний в истории. Проверка перехода относительно текущего состояния и обязательность записи истории входят в контракт операций записи.

Текущая карточка читается по состоянию из `listing`. Поисковая выдача может отставать в течение окна NFR-6. После архива запись доступна для хранения один год, а позиция в избранном отображается без содержимого как недоступная. При окончательной очистке удаление строки объявления каскадно удаляет её дочерние данные. Сервис также удаляет фото из файлового хранилища и данные из поискового представления.

При удалении аккаунта его избранное удаляется, ссылки на него в архиве и истории обнуляются. До удаления аккаунта обработчик удаляет его черновики и непубличные объявления, закрывает опубликованные объявления и очищает персональные сведения из сохраняемых данных, включая пользовательский текст, фото и точную геопозицию при необходимости. Очищенные поля архивных объявлений допускают отсутствие значений. Поисковое представление также должно получить удаление. Срок обработки запроса и правила резервного хранения согласуются по A-8.

## Покрытие запросов AP-1–AP-7

| Операция | Данные и поведение |
| --- | --- |
| AP-1 · Создание и отправка | Читает `category` и `attribute_definition`. Создаёт `listing`, `listing_attribute`, `listing_photo`. При отправке добавляет `moderation_submission` и событие перехода в `listing_status_history`. |
| AP-2 · Решение | Читает отправку по паре `listing_id, submission_id`. Меняет состояние объявления и решение в отправке, пишет историю в той же транзакции. При одобрении фиксирует `published_at`. |
| AP-3 · Поиск | Использует заголовок, описание, цену, статус, дату публикации и координаты из `listing`, типизированные фильтры из `listing_attribute`. Выдача включает опубликованные объявления и сортируется по цене или дате с дополнительным порядком по ID. Выбор средства полнотекстового поиска, фасетов и георадиуса остаётся за ADR. |
| AP-4 · Карточка | Читает `listing` по ID и актуальному статусу, добавляет `listing_photo` по позиции, атрибуты и публичное имя из `account`. |
| AP-5 · Избранное | Перед добавлением проверяет актуальный статус с блокировкой строки объявления до завершения записи. Повтор защищён PK пары. При чтении список сортируется по `added_at DESC, listing_id`, а состояние берётся из `listing`. |
| AP-6 · Архив | Блокирует `listing` по ID, проверяет владельца и состояние. Записывает `archived_at`, `archived_reason` и событие истории. Повтор с той же причиной возвращает исходную дату. |
| AP-7 · Очередь | Читает открытые `moderation_submission` для объявлений в состоянии `pending`. Сортирует по `submitted_at, listing_id`. |
