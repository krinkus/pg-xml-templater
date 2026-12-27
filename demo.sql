\set ON_ERROR_STOP on
SET plpgsql.check_asserts = on;

-- =============================================================================
-- 1. Основной демонстрационный шаблон WAYBILL_V1
-- =============================================================================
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
    (1, 'Document\Header\@docNumber',           'docNumber'),
    (1, 'Document\Header\@docDate',             'docDate'),
    (1, 'Document\Header\Supplier',             'supplierName'),
    (1, 'Document\Header\Supplier\@inn',        'supplierInn'),
    (1, 'Document\Header\Customer',             'customerName'),
    (1, 'Document\Header\Customer\@inn',        'customerInn'),
    (1, 'Document\Header\Comment',              'sessionComment'),
    (1, 'Document\Header\Note',                 'noteText'),
    (2, 'Document\Items\Table\Row[2]\@lineNo',  'lineNo'),
    (2, 'Document\Items\Table\Row[2]\Cell[1]',  'itemName'),
    (2, 'Document\Items\Table\Row[2]\Cell[2]',  'qty'),
    (2, 'Document\Items\Table\Row[2]\Cell[3]',  'amount');

CREATE TEMP TABLE IF NOT EXISTS _xml_session_vars (key text PRIMARY KEY, value text);
INSERT INTO _xml_session_vars (key, value) VALUES ('sessionComment', 'Срочная отгрузка со склада СПб');

-- =============================================================================
-- 2. Тест крайних случаев (CDATA, комментарии, кавычки, спецсимволы \, $, >)
-- =============================================================================
INSERT INTO public.xml_templates (id, code, description, template)
VALUES (
    2,
    'EDGE_CASES_V1',
    'Проверка CDATA, комментариев, одинарных кавычек и спецсимволов в атрибутах',
    '<?xml version="1.0" encoding="UTF-8"?>
<Order note="check id=''1''" id="0" status=''draft''>
    <Title><!-- комментарий не должен затереться -->old_title</Title>
    <SelfTag cond="x > 0" />
    <Payload><![CDATA[placeholder]]></Payload>
    <Items>
        <Item code="old" cond="a > b" />
    </Items>
</Order>'::xml
);

CREATE OR REPLACE FUNCTION public.demo_get_edge_header(p_doc_id integer)
RETURNS TABLE (js json)
LANGUAGE sql
AS $$
    SELECT row_to_json(t)
    FROM (
        SELECT
            '100'                           AS orderId,
            'confirmed & paid'              AS orderStatus,
            'Заказ $1 <срочный>'            AS titleText,
            'C:\1\path & test'              AS selfText,
            'raw <xml> & end ]]> marker'    AS cdataText
    ) t;
$$;

CREATE OR REPLACE FUNCTION public.demo_get_edge_items(p_doc_id integer)
RETURNS TABLE (js json)
LANGUAGE sql
AS $$
    SELECT row_to_json(t)
    FROM (
        SELECT 'A1' AS itemCode, 'Позиция \1' AS itemVal
        UNION ALL
        SELECT 'B2' AS itemCode, ''           AS itemVal
    ) t;
$$;

INSERT INTO public.xml_template_groups (id, template_id, sort_order, source_func, delete_from, repeat_from)
VALUES
    (3, 2, 10, 'demo_get_edge_header', NULL, NULL),
    (4, 2, 20, 'demo_get_edge_items',  'Order\Items', 'Order\Items\Item');

INSERT INTO public.xml_template_fields (group_id, xml_path, json_key)
VALUES
    (3, 'Order\@id',              'orderId'),
    (3, 'Order\@status',          'orderStatus'),
    (3, 'Order\Title',            'titleText'),
    (3, 'Order\SelfTag',          'selfText'),
    (3, 'Order\Payload',          'cdataText'),
    (4, 'Order\Items\Item\@code', 'itemCode'),
    (4, 'Order\Items\Item',       'itemVal');

-- =============================================================================
-- 3. Прогон всех юнит- и интеграционных тестов
-- =============================================================================
DO $$
DECLARE
    v_result_xml text;
    v_parsed_xml xml;
    v_empty_xml  text;
    v_edge_xml   text;
    v_res        text;
    v_xml        text;
    v_cnt        int;
    v_txt        text;
BEGIN
    -- -------------------------------------------------------------------------
    -- Блок 1. Юнит-тесты public.xml_set_attr
    -- -------------------------------------------------------------------------
    v_res := public.xml_set_attr('<item id="1" name="old">', 'name', 'new');
    ASSERT v_res = '<item id="1" name="new">', 'Test 1.1 failed: ' || v_res;

    v_res := public.xml_set_attr('<item id = ''1'' >', 'id', '42');
    ASSERT v_res = '<item id = ''42'' >', 'Test 1.2 failed: ' || v_res;

    v_res := public.xml_set_attr('<file path="old"/>', 'path', 'C:\1\test & "demo" $1');
    ASSERT v_res = '<file path="C:\1\test &amp; &quot;demo&quot; $1"/>', 'Test 1.3 failed: ' || v_res;

    v_res := public.xml_set_attr('<tag/>', 'dir', 'C:\1\dir');
    ASSERT v_res = '<tag dir="C:\1\dir"/>', 'Test 1.4a failed: ' || v_res;

    v_res := public.xml_set_attr('<tag>', 'dir', 'C:\1\dir');
    ASSERT v_res = '<tag dir="C:\1\dir">', 'Test 1.4b failed: ' || v_res;

    v_res := public.xml_set_attr('<tag id="1"/>', 'opt', NULL);
    ASSERT v_res = '<tag id="1"/>', 'Test 1.5a failed: ' || v_res;

    v_res := public.xml_set_attr('<tag id="1"/>', 'opt', '');
    ASSERT v_res = '<tag id="1"/>', 'Test 1.5b failed: ' || v_res;

    v_res := public.xml_set_attr('<node xml:lang="en" data.id="10"/>', 'data.id', '20');
    ASSERT v_res = '<node xml:lang="en" data.id="20"/>', 'Test 1.6 failed: ' || v_res;

    v_res := public.xml_set_attr('<item note="см. id=''999''" id="1"/>', 'id', '2');
    ASSERT v_res = '<item note="см. id=''999''" id="2"/>', 'Test 1.7 failed: ' || v_res;

    v_res := public.xml_set_attr('<item' || E'\n' || '  id="1"' || E'\n' || '/>', 'name', 'val');
    ASSERT v_res = '<item' || E'\n' || '  id="1" name="val"' || E'\n' || '/>', 'Test 1.8 failed: ' || v_res;

    -- -------------------------------------------------------------------------
    -- Блок 2. Юнит-тесты public.xml_parse_nodes
    -- -------------------------------------------------------------------------
    v_xml := $xml$<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE root [<!ELEMENT root ANY>]>
<!-- Многострочный
     комментарий с <тегами> -->
<root attr="a > b" single='x > y'>
    <empty></empty>
    <self val="1 > 0"/>
    <cdata><![CDATA[Текст <внутри> & CDATA
    на две строки]]></cdata>
    <nested><nested>deep</nested></nested>
</root>$xml$;

    SELECT content INTO v_txt
    FROM public.xml_parse_nodes(v_xml)
    WHERE content LIKE '<![CDATA[%';
    ASSERT v_txt = '<![CDATA[Текст <внутри> & CDATA' || E'\n' || '    на две строки]]>',
        'Test 2.1 CDATA failed: ' || COALESCE(v_txt, 'NULL');

    SELECT COUNT(*) INTO v_cnt
    FROM public.xml_parse_nodes(v_xml)
    WHERE content LIKE '<!--%-->';
    ASSERT v_cnt = 1, 'Test 2.2 comment failed, count=' || v_cnt;

    SELECT COUNT(*) INTO v_cnt
    FROM public.xml_parse_nodes(v_xml)
    WHERE tag_name = 'root' AND NOT is_closing AND end_id IS NOT NULL;
    ASSERT v_cnt = 1, 'Test 2.3 root attribute with > failed';

    SELECT COUNT(*) INTO v_cnt
    FROM public.xml_parse_nodes(v_xml) n
    JOIN public.xml_parse_nodes(v_xml) p ON p.node_id = n.parent_id
    WHERE p.tag_name = 'empty' AND n.tag_name IS NULL AND n.content = '';
    ASSERT v_cnt = 1, 'Test 2.4 empty tag text node failed';

    SELECT COUNT(*) INTO v_cnt
    FROM public.xml_parse_nodes(v_xml) outer_n
    JOIN public.xml_parse_nodes(v_xml) inner_n ON inner_n.parent_id = outer_n.node_id
    WHERE outer_n.tag_name = 'nested' AND NOT outer_n.is_closing
      AND inner_n.tag_name = 'nested' AND NOT inner_n.is_closing
      AND outer_n.end_id > inner_n.end_id;
    ASSERT v_cnt = 1, 'Test 2.5 nested identical tags failed';

    -- -------------------------------------------------------------------------
    -- Блок 3. Основной интеграционный тест WAYBILL_V1
    -- -------------------------------------------------------------------------
    v_result_xml := public.xml_render_template(1, 42);
    v_parsed_xml := v_result_xml::xml;

    IF v_result_xml NOT LIKE '%Ромашка &amp; Ко%' THEN
        RAISE EXCEPTION 'Test 3.1 failed: supplierName not rendered properly';
    END IF;

    IF v_result_xml NOT LIKE '%Срочная отгрузка со склада СПб%' THEN
        RAISE EXCEPTION 'Test 3.2 failed: session override not applied';
    END IF;

    IF v_result_xml NOT LIKE '%<Note>Самозакрывающийся тег раскрыт</Note>%' THEN
        RAISE EXCEPTION 'Test 3.3 failed: self-closing tag <Note /> was not expanded';
    END IF;

    IF v_result_xml NOT LIKE '%<EmptyFlag />%' THEN
        RAISE EXCEPTION 'Test 3.4 failed: untouched self-closing tag <EmptyFlag /> was altered';
    END IF;

    IF v_result_xml NOT LIKE '%lineNo="2"%' THEN
        RAISE EXCEPTION 'Test 3.5 failed: second row was not cloned';
    END IF;

    v_empty_xml := public.xml_render_template(1, -1);
    PERFORM v_empty_xml::xml;

    IF v_empty_xml LIKE '%<Table>%' THEN
        RAISE EXCEPTION 'Test 3.6 failed: empty table section was not deleted';
    END IF;

    -- -------------------------------------------------------------------------
    -- Блок 4. Интеграционный тест крайних случаев EDGE_CASES_V1 (после ::xml)
    -- -------------------------------------------------------------------------
    v_edge_xml := public.xml_render_template(2, 1);
    PERFORM v_edge_xml::xml;

    IF v_edge_xml NOT LIKE '%note="check id=''1''"%' THEN
        RAISE EXCEPTION 'Test 4.1 failed: note attribute corrupted: %', v_edge_xml;
    END IF;

    IF v_edge_xml NOT LIKE '%id="100"%' THEN
        RAISE EXCEPTION 'Test 4.2 failed: id attribute not updated: %', v_edge_xml;
    END IF;

    IF v_edge_xml NOT LIKE '%status="confirmed &amp; paid"%' THEN
        RAISE EXCEPTION 'Test 4.3 failed: status attribute failed: %', v_edge_xml;
    END IF;

    IF v_edge_xml NOT LIKE '%<!-- комментарий не должен затереться -->%' THEN
        RAISE EXCEPTION 'Test 4.4 failed: comment inside <Title> was overwritten: %', v_edge_xml;
    END IF;

    IF v_edge_xml NOT LIKE '%Заказ $1 &lt;срочный&gt;%' THEN
        RAISE EXCEPTION 'Test 4.5 failed: title text escaping failed: %', v_edge_xml;
    END IF;

    IF v_edge_xml NOT LIKE '%<SelfTag cond="x &gt; 0">C:\1\path &amp; test</SelfTag>%' THEN
        RAISE EXCEPTION 'Test 4.6 failed: self-closing tag expansion failed: %', v_edge_xml;
    END IF;

    IF v_edge_xml NOT LIKE '%<![CDATA[raw <xml> & end ]]]]><![CDATA[> marker]]>%' THEN
        RAISE EXCEPTION 'Test 4.7 failed: CDATA escaping/splitting failed: %', v_edge_xml;
    END IF;

    IF v_edge_xml NOT LIKE '%<Item code="A1" cond="a &gt; b">Позиция \1</Item>%' THEN
        RAISE EXCEPTION 'Test 4.8 failed: first item expansion failed: %', v_edge_xml;
    END IF;

    IF v_edge_xml NOT LIKE '%<Item code="B2" cond="a &gt; b"/>%' THEN
        RAISE EXCEPTION 'Test 4.9 failed: empty second item must stay self-closing: %', v_edge_xml;
    END IF;

    RAISE NOTICE 'ALL TESTS PASSED! Generated WAYBILL XML:%', E'\n' || v_result_xml;
END;
$$;
