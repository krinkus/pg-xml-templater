INSERT INTO public.xml_templates (id, code, description, template)
VALUES (
    1,
    'WAYBILL_V1',
    'Товарная накладная с шапкой и динамическим списком позиций',
    '<?xml version="1.0" encoding="UTF-8"?>
<Document xmlns="urn:example:waybill:v1">
    <Header docNumber="000" docDate="2000-01-01">
        <Supplier inn="">Шаблон Поставщика</Supplier>
        <Customer inn="">Шаблон Покупателя</Customer>
        <Comment></Comment>
        <Note />
        <EmptyFlag />
    </Header>
    <Items>
        <Table>
            <Row type="header">
                <Cell>Наименование</Cell>
                <Cell>Количество</Cell>
                <Cell>Сумма</Cell>
            </Row>
            <Row type="data" lineNo="1">
                <Cell>Товар</Cell>
                <Cell>0</Cell>
                <Cell>0.00</Cell>
            </Row>
        </Table>
    </Items>
</Document>'::xml
);

CREATE OR REPLACE FUNCTION public.demo_get_waybill_header(p_doc_id integer)
RETURNS TABLE (js json)
LANGUAGE sql
AS $$
    SELECT row_to_json(t)
    FROM (
        SELECT
            'WB-' || p_doc_id::text AS docNumber,
            '2026-12-23'            AS docDate,
            'ООО "Ромашка & Ко"'    AS supplierName,
            '7701234567'            AS supplierInn,
            'АО "Вектор"'           AS customerName,
            '7810987654'            AS customerInn,
            'Самозакрывающийся тег раскрыт' AS noteText
    ) t;
$$;

CREATE OR REPLACE FUNCTION public.demo_get_waybill_items(p_doc_id integer)
RETURNS TABLE (js json)
LANGUAGE sql
AS $$
    SELECT row_to_json(t)
    FROM (
        SELECT 1 AS lineNo, 'Контейнер 40ft HC' AS itemName, 2 AS qty, '340000.00' AS amount
        WHERE p_doc_id > 0
        UNION ALL
        SELECT 2 AS lineNo, 'Пломба запорная'   AS itemName, 4 AS qty, '1200.00'   AS amount
        WHERE p_doc_id > 0
    ) t;
$$;

INSERT INTO public.xml_template_groups (id, template_id, sort_order, source_func, delete_from, repeat_from)
VALUES
    (1, 1, 10, 'demo_get_waybill_header', NULL, NULL),
    (2, 1, 20, 'demo_get_waybill_items',  'Document\Items\Table', 'Document\Items\Table\Row[2]');

INSERT INTO public.xml_template_fields (group_id, xml_path, json_key)
VALUES
    (1, 'Document\Header\@docNumber',        'docNumber'),
    (1, 'Document\Header\@docDate',          'docDate'),
    (1, 'Document\Header\Supplier',          'supplierName'),
    (1, 'Document\Header\Supplier\@inn',     'supplierInn'),
    (1, 'Document\Header\Customer',          'customerName'),
    (1, 'Document\Header\Customer\@inn',     'customerInn'),
    (1, 'Document\Header\Comment',           'sessionComment'),
    (1, 'Document\Header\Note',              'noteText'),
    (2, 'Document\Items\Table\Row[2]\@lineNo',  'lineNo'),
    (2, 'Document\Items\Table\Row[2]\Cell[1]',  'itemName'),
    (2, 'Document\Items\Table\Row[2]\Cell[2]',  'qty'),
    (2, 'Document\Items\Table\Row[2]\Cell[3]',  'amount');

CREATE TEMP TABLE IF NOT EXISTS _xml_session_vars (key text PRIMARY KEY, value text);
INSERT INTO _xml_session_vars (key, value) VALUES ('sessionComment', 'Срочная отгрузка со склада СПб');

DO $$
DECLARE
    v_result_xml text;
    v_parsed_xml xml;
    v_empty_xml  text;
BEGIN
    v_result_xml := public.xml_render_template(1, 42);
    v_parsed_xml := v_result_xml::xml;

    IF v_result_xml NOT LIKE '%Ромашка &amp; Ко%' THEN
        RAISE EXCEPTION 'Test failed: supplierName not rendered properly';
    END IF;

    IF v_result_xml NOT LIKE '%Срочная отгрузка со склада СПб%' THEN
        RAISE EXCEPTION 'Test failed: session override not applied';
    END IF;

    IF v_result_xml NOT LIKE '%<Note>Самозакрывающийся тег раскрыт</Note>%' THEN
        RAISE EXCEPTION 'Test failed: self-closing tag <Note /> was not expanded';
    END IF;

    IF v_result_xml NOT LIKE '%<EmptyFlag />%' THEN
        RAISE EXCEPTION 'Test failed: untouched self-closing tag <EmptyFlag /> was altered';
    END IF;

    IF v_result_xml NOT LIKE '%lineNo="2"%' THEN
        RAISE EXCEPTION 'Test failed: second row was not cloned';
    END IF;

    v_empty_xml := public.xml_render_template(1, -1);
    PERFORM v_empty_xml::xml;

    IF v_empty_xml LIKE '%<Table>%' THEN
        RAISE EXCEPTION 'Test failed: empty table section was not deleted';
    END IF;

    RAISE NOTICE 'ALL TESTS PASSED! Generated XML:%', E'\n' || v_result_xml;
END;
$$;
