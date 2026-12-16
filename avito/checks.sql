-- Запуск в тестовой БД после schema.sql. Данные откатываются.
BEGIN;
CREATE FUNCTION pg_temp.must_fail(stmt text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE stmt;
    EXCEPTION WHEN raise_exception OR check_violation THEN
        RETURN;
    END;
    RAISE EXCEPTION 'Ожидался запрет операции %', stmt;
END $$;

INSERT INTO users (id, role) OVERRIDING SYSTEM VALUE VALUES (1,'user'),(2,'user'),(3,'moderator');
SELECT pg_temp.must_fail($q$INSERT INTO users(role) VALUES ('seller')$q$);
INSERT INTO categories (id,name) OVERRIDING SYSTEM VALUE VALUES (1,'Телефоны');
INSERT INTO category_attributes VALUES (1,'memory_gb','number',true),(1,'color','string',false);
SET LOCAL app.user_id = '1';
INSERT INTO listings (id,owner_id,category_id,city,latitude,longitude,title,price_kopecks,photo_keys)
OVERRIDING SYSTEM VALUE VALUES (1,1,1,'Екатеринбург',56.84,60.61,'Телефон',1500000,ARRAY['a.jpg','b.jpg']);
SELECT pg_temp.must_fail($q$UPDATE listings SET status='pending' WHERE id=1$q$);
UPDATE listings SET attributes='{"memory_gb":128,"color":"синий"}',status='pending' WHERE id=1;
SELECT pg_temp.must_fail($q$UPDATE listings SET status='published' WHERE id=1$q$);
SET LOCAL app.user_id = '3';
SELECT pg_temp.must_fail($q$UPDATE listings SET status='rejected' WHERE id=1$q$);
SELECT pg_temp.must_fail($q$UPDATE listings SET status='published',title='Подмена' WHERE id=1$q$);
SET LOCAL app.rejection_reason = 'Уточните модель';
UPDATE listings SET status='rejected' WHERE id=1;
SET LOCAL app.user_id = '2';
SELECT pg_temp.must_fail($q$UPDATE listings SET title='Чужой текст' WHERE id=1$q$);
SET LOCAL app.user_id = '1';
UPDATE listings SET title='Телефон S',status='pending' WHERE id=1;
SET LOCAL app.user_id = '3';
UPDATE listings SET status='published' WHERE id=1;
SELECT pg_temp.must_fail($q$INSERT INTO favorites VALUES (3,1)$q$);
SET LOCAL app.user_id = '2';
INSERT INTO favorites VALUES (2,1) ON CONFLICT DO NOTHING;
INSERT INTO favorites VALUES (2,1) ON CONFLICT DO NOTHING;
INSERT INTO messages (listing_id,sender_id,recipient_id,body) VALUES (1,2,1,'Ещё продаёте?');
INSERT INTO reviews (listing_id,author_id,rating) VALUES (1,2,5);
INSERT INTO reports (listing_id,author_id,reason) VALUES (1,2,'Дубликат');
SELECT pg_temp.must_fail($q$UPDATE reports SET moderator_id=2,upheld=false$q$);
SELECT pg_temp.must_fail($q$UPDATE listings SET status='sold' WHERE id=1$q$);
SET LOCAL app.user_id = '3';
UPDATE reports SET moderator_id=3,upheld=false;
SET LOCAL app.user_id = '1';
INSERT INTO promotions VALUES ('payment1',1,5000,now(),now()+interval '1 day');
UPDATE listings SET status='sold' WHERE id=1;
UPDATE listings SET status='archived' WHERE id=1;
DO $$ BEGIN
    ASSERT (SELECT count(*) FROM status_history WHERE listing_id=1) = 7;
    ASSERT (SELECT reason FROM status_history WHERE status='rejected') = 'Уточните модель';
    ASSERT (SELECT count(*) FROM favorites) = 1;
    ASSERT (SELECT photo_keys[1] FROM listings WHERE id=1) = 'a.jpg';
END $$;
RESET app.user_id;
DELETE FROM listings WHERE id=1;
DO $$ BEGIN
    ASSERT (SELECT listing_id IS NULL FROM messages);
    ASSERT (SELECT listing_id IS NULL FROM promotions);
    ASSERT NOT EXISTS (SELECT FROM favorites);
END $$;

-- AP-1 и AP-3. Номер этажа и этажность дома — разные фильтры.
INSERT INTO categories (id,name) OVERRIDING SYSTEM VALUE VALUES (2,'Квартиры');
INSERT INTO category_attributes (category_id,code,value_type,required,min_value) VALUES
    (2,'area_m2','number',true,0.01), (2,'floor','integer',true,1),
    (2,'floors_total','integer',true,1);
SET LOCAL app.user_id = '1';
INSERT INTO listings (owner_id,category_id,city,latitude,longitude,title,price_kopecks,attributes)
SELECT 1,2,'Екатеринбург',56.84,60.61,'Квартира',500000000,
       jsonb_build_object('floor',f,'floors_total',t,'area_m2',area)
FROM (VALUES (2,10,99.5),(1,3,35.5),(2,2,52.4)) AS sample(f,t,area);
SELECT pg_temp.must_fail($q$UPDATE listings SET status='pending',
    attributes=attributes || '{"floors_total":"3"}' WHERE category_id=2$q$);
SELECT pg_temp.must_fail($q$UPDATE listings SET status='pending',
    attributes=attributes || '{"floor":2.5}' WHERE category_id=2$q$);
SELECT pg_temp.must_fail($q$UPDATE listings SET status='pending',
    attributes=attributes || '{"area_m2":0}' WHERE category_id=2$q$);
SELECT pg_temp.must_fail($q$UPDATE listings SET status='pending',
    attributes=attributes || '{"memory_gb":128}' WHERE category_id=2$q$);
SELECT pg_temp.must_fail($q$UPDATE listings SET status='pending',
    attributes=attributes || '{"floor":4,"floors_total":3}' WHERE category_id=2$q$);
UPDATE listings SET status='pending' WHERE category_id=2;
SET LOCAL app.user_id = '3';
UPDATE listings SET status='published' WHERE category_id=2;
DO $$ BEGIN
    ASSERT (SELECT array_agg(n ORDER BY n, id) FROM (
        SELECT id,numeric_attribute(attributes,'floors_total') n
        FROM listings WHERE category_id=2 AND status='published'
    ) s) = ARRAY[2,3,10]::numeric[];
    ASSERT (SELECT count(*) FROM listings WHERE category_id=2 AND status='published'
            AND numeric_attribute(attributes,'floors_total') IN (2,3)) = 2;
    ASSERT (SELECT count(*) FROM listings WHERE category_id=2 AND status='published'
            AND numeric_attribute(attributes,'floor')=2
            AND numeric_attribute(attributes,'floors_total') IN (2,3)) = 1;
END $$;
ROLLBACK;
