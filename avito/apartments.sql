-- Пример настройки категории после schema.sql. Существующие правила сохраняются.
BEGIN;
INSERT INTO categories (name) VALUES ('Квартиры') ON CONFLICT DO NOTHING;
INSERT INTO category_attributes (category_id, code, value_type, required, min_value)
SELECT c.id, a.code, a.value_type, true, a.min_value
FROM categories c CROSS JOIN (VALUES
    ('area_m2',      'number',  0.01),
    ('floor',        'integer', 1),
    ('floors_total', 'integer', 1)
) AS a(code, value_type, min_value)
WHERE c.name = 'Квартиры'
ON CONFLICT DO NOTHING;
COMMIT;

-- AP-3. Только дома в два или три этажа, сначала двухэтажные.
SELECT id, title, numeric_attribute(attributes, 'floor') AS floor,
       numeric_attribute(attributes, 'floors_total') AS floors_total,
       numeric_attribute(attributes, 'area_m2') AS area_m2
FROM listings
WHERE category_id = (SELECT id FROM categories WHERE name = 'Квартиры')
  AND status = 'published'
  AND numeric_attribute(attributes, 'floors_total') IN (2, 3)
ORDER BY floors_total, id;
