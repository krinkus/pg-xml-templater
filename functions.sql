CREATE OR REPLACE FUNCTION public.xml_escape_text(p_val text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
    SELECT replace(
        replace(
            replace(
                replace(
                    replace(COALESCE(p_val, ''), '&', '&amp;'),
                    '<', '&lt;'
                ),
                '>', '&gt;'
            ),
            '"', '&quot;'
        ),
        '''', '&apos;'
    );
$$;

CREATE OR REPLACE FUNCTION public.xml_set_attr(
    p_tag  text,
    p_attr text,
    p_val  text
)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_match   text[];
    v_escaped text;
BEGIN
    IF p_val IS NOT NULL THEN
        v_escaped := substring(
            xmlelement(name x, xmlattributes(p_val AS v))::text
            FROM '^<x v="(.*)"/>$'
        );
    END IF;

    -- 1. Ищем существующий атрибут строго от начала тега ^
    v_match := regexp_match(
        p_tag,
        '^(<[^\s/>]+(?:\s+[^\s=]+\s*=\s*(?:"[^"]*"|''[^'']*''))*?\s+'
        || regexp_replace(p_attr, '([.*+?^${}()|[\]\\])', '\\\1', 'g')
        || '\s*=\s*)(["''])(.*?)\2(.*)$',
        's'
    );

    IF v_match IS NOT NULL THEN
        IF v_match[2] = '''' AND v_escaped IS NOT NULL THEN
            v_escaped := replace(v_escaped, '''', '&apos;');
        END IF;

        RETURN v_match[1] || v_match[2] || COALESCE(v_escaped, '') || v_match[2] || v_match[4];
    END IF;

    -- 2. Добавляем новый атрибут перед > или />
    IF COALESCE(p_val, '') <> '' THEN
        v_match := regexp_match(
            p_tag,
            '^(<[^\s/>]+(?:\s+[^\s=]+\s*=\s*(?:"[^"]*"|''[^'']*''))*)(\s*/?>)$',
            's'
        );
        IF v_match IS NOT NULL THEN
            RETURN v_match[1] || ' ' || p_attr || '="' || v_escaped || '"' || v_match[2];
        END IF;
    END IF;

    RETURN p_tag;
END;
$$;

CREATE OR REPLACE FUNCTION public.xml_parse_nodes(p_xml text)
RETURNS TABLE (
    node_id    bigint,
    content    text,
    parent_id  bigint,
    end_id     bigint,
    tag_name   text,
    is_closing boolean
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_rec record;
BEGIN
    DROP TABLE IF EXISTS _xml_nodes_raw;
    CREATE TEMP TABLE _xml_nodes_raw (
        node_id    bigint PRIMARY KEY,
        content    text,
        parent_id  bigint,
        end_id     bigint,
        tag_name   text,
        is_closing boolean NOT NULL DEFAULT false,
        is_self    boolean NOT NULL DEFAULT false
    ) ON COMMIT DROP;

    -- Токенизация с поддержкой:
    -- 1. <![CDATA[ ... ]]>
    -- 2. <!-- ... -->
    -- 3. <?...?> и <!...> (включая DOCTYPE с [...])
    -- 4. Обычных тегов с учётом кавычек внутри атрибутов (даже если там есть >)
    -- 5. Текстовых узлов
    INSERT INTO _xml_nodes_raw (node_id, content, tag_name, is_closing, is_self)
    SELECT
        row_number() OVER () * 2 AS node_id,
        t.tok AS content,
        CASE
            WHEN t.tok ~ '^<[^!?/]' THEN
                trim((regexp_match(t.tok, '^<([^\s/>]+)'))[1])
            WHEN t.tok ~ '^</' THEN
                trim((regexp_match(t.tok, '^</([^\s>]+)'))[1])
            ELSE NULL
        END AS tag_name,
        (t.tok ~ '^</') AS is_closing,
        (t.tok ~ '^<[^!?](?:[^"''>]|"[^"]*"|''[^'']*'')*/>$') AS is_self
    FROM (
        SELECT (regexp_matches(
            p_xml,
            '<!\[CDATA\[.*?\]\]>|<!--.*?-->|<\?.*?\?>|<!(?:\[[^\]]*\]|[^>])*>|<(?:[^"''>]|"[^"]*"|''[^'']*'')*>|[^<]+',
            'gs'
        ))[1] AS tok
    ) t;

    -- Вставляем пустые текстовые узлы внутрь пустых парных тегов (<tag></tag>)
    INSERT INTO _xml_nodes_raw (node_id, content, is_closing, is_self)
    SELECT
        a.node_id + 1,
        '',
        false,
        false
    FROM _xml_nodes_raw a
    JOIN _xml_nodes_raw b ON b.node_id = a.node_id + 2
    WHERE a.tag_name IS NOT NULL
      AND NOT a.is_closing
      AND NOT a.is_self
      AND b.is_closing
      AND b.tag_name = a.tag_name;

    -- Поиск парного закрывающего тега через нулевой баланс вложенности
    UPDATE _xml_nodes_raw s
    SET end_id = pairs.end_node_id
    FROM (
        SELECT
            o.node_id AS start_node_id,
            MIN(c.node_id) AS end_node_id
        FROM _xml_nodes_raw o
        JOIN _xml_nodes_raw c
          ON c.tag_name = o.tag_name
         AND c.is_closing
         AND c.node_id > o.node_id
         AND COALESCE((
             SELECT SUM(CASE WHEN m.is_closing THEN -1 ELSE 1 END)
             FROM _xml_nodes_raw m
             WHERE m.node_id > o.node_id
               AND m.node_id < c.node_id
               AND m.tag_name = o.tag_name
               AND NOT m.is_self
         ), 0) = 0
        WHERE o.tag_name IS NOT NULL
          AND NOT o.is_closing
          AND NOT o.is_self
        GROUP BY o.node_id
    ) pairs
    WHERE s.node_id = pairs.start_node_id;

    -- Проставляем непосредственного родителя проходом сверху вниз
    FOR v_rec IN
        SELECT n.node_id, n.end_id
        FROM _xml_nodes_raw n
        WHERE n.end_id IS NOT NULL
        ORDER BY n.node_id
    LOOP
        UPDATE _xml_nodes_raw r
        SET parent_id = v_rec.node_id
        WHERE r.node_id > v_rec.node_id
          AND r.node_id < v_rec.end_id;
    END LOOP;

    RETURN QUERY
    SELECT
        n.node_id,
        n.content,
        n.parent_id,
        n.end_id,
        n.tag_name,
        n.is_closing
    FROM _xml_nodes_raw n
    ORDER BY n.node_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.xml_find_node(p_path text)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_updated int;
    v_result  bigint;
BEGIN
    IF p_path IS NULL OR trim(p_path) = '' THEN
        RETURN NULL;
    END IF;

    DROP TABLE IF EXISTS _xml_path_steps;
    CREATE TEMP TABLE _xml_path_steps (
        step_no  int PRIMARY KEY,
        tag_name text NOT NULL,
        item_pos int NOT NULL DEFAULT 1,
        found_id bigint
    ) ON COMMIT DROP;

    INSERT INTO _xml_path_steps (step_no, tag_name, item_pos)
    SELECT
        row_number() OVER (ORDER BY u.ord) AS step_no,
        CASE
            WHEN u.elem ~ '\[[0-9]+\]$' THEN regexp_replace(trim(u.elem), '\[[0-9]+\]$', '')
            ELSE trim(u.elem)
        END AS tag_name,
        CASE
            WHEN u.elem ~ '\[[0-9]+\]$' THEN (regexp_match(trim(u.elem), '\[([0-9]+)\]$'))[1]::int
            ELSE 1
        END AS item_pos
    FROM unnest(string_to_array(p_path, '\')) WITH ORDINALITY AS u(elem, ord)
    WHERE trim(u.elem) <> '';

    LOOP
        WITH next_step AS (
            SELECT min(step_no) AS step_no
            FROM _xml_path_steps
            WHERE found_id IS NULL
        ),
        candidates AS (
            SELECT
                s.step_no,
                s.item_pos,
                d.node_id,
                row_number() OVER (ORDER BY d.node_id) AS rn
            FROM next_step ns
            JOIN _xml_path_steps s ON s.step_no = ns.step_no
            LEFT JOIN _xml_path_steps prev ON prev.step_no = ns.step_no - 1
            JOIN _xml_doc d
              ON d.tag_name = s.tag_name
             AND NOT d.is_closing
             AND (
                 (prev.step_no IS NULL AND d.parent_id IS NULL)
                 OR (prev.step_no IS NOT NULL AND d.parent_id = prev.found_id)
             )
        ),
        upd AS (
            UPDATE _xml_path_steps target
            SET found_id = c.node_id
            FROM candidates c
            WHERE target.step_no = c.step_no
              AND c.rn = c.item_pos
            RETURNING 1
        )
        SELECT count(*) INTO v_updated FROM upd;

        EXIT WHEN v_updated = 0;
    END LOOP;

    IF EXISTS (SELECT 1 FROM _xml_path_steps WHERE found_id IS NULL) THEN
        RETURN NULL;
    END IF;

    SELECT found_id INTO v_result
    FROM _xml_path_steps
    ORDER BY step_no DESC
    LIMIT 1;

    RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.xml_clone_subtree(p_group_id integer)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
    v_row       record;
    v_ord       record;
    v_from_id   bigint;
    v_to_id     bigint;
    v_block_len bigint;
    v_shift     bigint;
    v_idx       bigint := 0;
BEGIN
    SELECT
        m.repeat_from_id,
        COALESCE(
            m.repeat_to_id,
            (SELECT end_id FROM _xml_doc WHERE node_id = m.repeat_from_id),
            m.repeat_from_id
        )
    INTO v_from_id, v_to_id
    FROM _xml_mappings m
    WHERE m.group_id = p_group_id
    LIMIT 1;
    
    IF v_from_id IS NULL OR v_to_id IS NULL THEN
        RETURN;
    END IF;

    DROP TABLE IF EXISTS _xml_cloned_buffer;
    CREATE TEMP TABLE _xml_cloned_buffer (
        seq_id     bigint GENERATED ALWAYS AS IDENTITY,
        content    text,
        parent_id  bigint,
        end_id     bigint,
        tag_name   text,
        is_closing boolean
    ) ON COMMIT DROP;

    DROP TABLE IF EXISTS _xml_slice;
    CREATE TEMP TABLE _xml_slice (
        node_id    bigint PRIMARY KEY,
        content    text,
        parent_id  bigint,
        end_id     bigint,
        tag_name   text,
        is_closing boolean
    ) ON COMMIT DROP;

    SELECT count(*) INTO v_block_len
    FROM _xml_doc
    WHERE node_id BETWEEN v_from_id AND v_to_id;

    -- Для каждой записи из источника данных клонируем срез узлов и заполняем значения
    FOR v_row IN SELECT js FROM _xml_rows LOOP
        TRUNCATE TABLE _xml_slice;

        INSERT INTO _xml_slice (node_id, content, parent_id, end_id, tag_name, is_closing)
        SELECT node_id, content, parent_id, end_id, tag_name, is_closing
        FROM _xml_doc
        WHERE node_id BETWEEN v_from_id AND v_to_id;

        FOR v_ord IN
            SELECT DISTINCT upd_order
            FROM _xml_mappings
            WHERE group_id = p_group_id
            ORDER BY upd_order
        LOOP
            UPDATE _xml_slice sl
            SET content = CASE
                WHEN m.is_attr THEN
                    public.xml_set_attr(sl.content, m.attr_name, kv.value)
                WHEN sl.node_id = m.target_node_id
                     AND sl.content ~ '^<[^!?](?:[^"''>]|"[^"]*"|''[^'']*'')*/>$' THEN
                    CASE
                        WHEN COALESCE(kv.value, '') <> '' THEN
                            (regexp_match(
                                sl.content,
                                '^(<[^\s/>]+(?:\s+[^\s=]+\s*=\s*(?:"[^"]*"|''[^'']*''))*)\s*/\s*>$',
                                's'
                                ))[1] || '>' || public.xml_escape_text(kv.value) || '</' || sl.tag_name || '>'
                        ELSE
                            sl.content
                    END
                WHEN sl.content LIKE '<![CDATA[%' THEN
                    '<![CDATA[' || replace(COALESCE(kv.value, ''), ']]>', ']]]]><![CDATA[>') || ']]>'
                ELSE
                    public.xml_escape_text(kv.value)
            END
            FROM _xml_mappings m
            JOIN json_each_text(v_row.js) kv ON lower(kv.key) = lower(m.json_key)
            WHERE m.group_id = p_group_id
              AND m.upd_order = v_ord.upd_order
              AND (
                  (m.is_attr AND sl.node_id = m.target_node_id)
                  OR (NOT m.is_attr AND sl.node_id = m.target_node_id AND sl.content ~ '^<[^!?](?:[^"''>]|"[^"]*"|''[^'']*'')*/>$')
                  OR (NOT m.is_attr AND sl.parent_id = m.target_node_id AND sl.tag_name IS NULL AND NOT sl.is_closing AND (sl.content !~ '^<' OR sl.content LIKE '<![CDATA[%'))
              );
        END LOOP;
            
        INSERT INTO _xml_cloned_buffer (content, parent_id, end_id, tag_name, is_closing)
        SELECT
            content,
            CASE WHEN parent_id >= v_from_id THEN parent_id + v_idx * v_block_len ELSE parent_id END,
            CASE WHEN end_id >= v_from_id THEN end_id + v_idx * v_block_len ELSE end_id END,
            tag_name,
            is_closing
        FROM _xml_slice
        ORDER BY node_id;

        v_idx := v_idx + 1;
    END LOOP;

    -- Удаляем исходный шаблонный блок и сдвигаем индексы всех последующих узлов
    DELETE FROM _xml_doc
    WHERE node_id BETWEEN v_from_id AND v_to_id;

    v_shift := (v_idx - 1) * v_block_len;

    UPDATE _xml_doc SET node_id   = node_id   + v_shift WHERE node_id   > v_to_id;
    UPDATE _xml_doc SET parent_id = parent_id + v_shift WHERE parent_id > v_to_id;
    UPDATE _xml_doc SET end_id    = end_id    + v_shift WHERE end_id    > v_to_id;

    UPDATE _xml_mappings SET repeat_from_id = repeat_from_id + v_shift WHERE repeat_from_id > v_to_id;
    UPDATE _xml_mappings SET repeat_to_id   = repeat_to_id   + v_shift WHERE repeat_to_id   > v_to_id;
    UPDATE _xml_mappings SET target_node_id = target_node_id + v_shift WHERE target_node_id > v_to_id;

    INSERT INTO _xml_doc (node_id, content, parent_id, end_id, tag_name, is_closing)
    SELECT
        v_from_id + row_number() OVER (ORDER BY seq_id) - 1,
        content,
        parent_id,
        end_id,
        tag_name,
        is_closing
    FROM _xml_cloned_buffer
    ORDER BY seq_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.xml_render_template(
    p_template_id integer,
    p_param       integer
)
RETURNS text
LANGUAGE plpgsql
AS $$
DECLARE
    v_grp      record;
    v_ord      record;
    v_subgrp   record;
    v_js       json;
    v_del_end  bigint;
BEGIN
    -- Сессионная таблица переопределения переменных
    CREATE TEMP TABLE IF NOT EXISTS _xml_session_vars (
        key   text PRIMARY KEY,
        value text
    );

    -- 1. Разбираем эталонный шаблон в рабочее дерево узлов
    DROP TABLE IF EXISTS _xml_doc;
    CREATE TEMP TABLE _xml_doc ON COMMIT DROP AS
    SELECT p.*
    FROM public.xml_templates t
    CROSS JOIN LATERAL public.xml_parse_nodes(t.template::text) p
    WHERE t.id = p_template_id;

    IF NOT EXISTS (SELECT 1 FROM _xml_doc) THEN
        RAISE EXCEPTION 'XML template with id=% not found or empty', p_template_id;
    END IF;

    -- 2. Формируем таблицу маппинга путей на узлы дерева
    DROP TABLE IF EXISTS _xml_mappings;
    CREATE TEMP TABLE _xml_mappings (
        map_id         int PRIMARY KEY,
        group_id       int NOT NULL,
        source_func    varchar(255) NOT NULL,
        json_key       varchar(255) NOT NULL,
        is_attr        boolean NOT NULL DEFAULT false,
        attr_name      text,
        tag_path       text NOT NULL,
        target_node_id bigint,
        val            text,
        delete_from_id bigint,
        delete_to_id   bigint,
        repeat_from_id bigint,
        repeat_to_id   bigint,
        upd_order      int
    ) ON COMMIT DROP;

    FOR v_grp IN
        SELECT
            g.id,
            g.source_func,
            public.xml_find_node(g.delete_from) AS del_from_id,
            public.xml_find_node(g.delete_to)   AS del_to_id,
            public.xml_find_node(g.repeat_from) AS rep_from_id,
            public.xml_find_node(g.repeat_to)   AS rep_to_id
        FROM public.xml_template_groups g
        WHERE g.template_id = p_template_id
        ORDER BY g.sort_order, g.id
    LOOP
        INSERT INTO _xml_mappings (
            map_id, group_id, source_func, json_key, is_attr, attr_name, tag_path,
            delete_from_id, delete_to_id, repeat_from_id, repeat_to_id
        )
        SELECT
            f.id,
            v_grp.id,
            v_grp.source_func,
            f.json_key,
            (f.xml_path ~ '\\@[^\\]+$'),
            CASE
                WHEN f.xml_path ~ '\\@[^\\]+$' THEN (regexp_match(f.xml_path, '\\@([^\\]+)$'))[1]
                ELSE NULL
            END,
            CASE
                WHEN f.xml_path ~ '\\@[^\\]+$' THEN regexp_replace(f.xml_path, '\\@[^\\]+$', '')
                ELSE f.xml_path
            END,
            v_grp.del_from_id,
            v_grp.del_to_id,
            v_grp.rep_from_id,
            v_grp.rep_to_id
        FROM public.xml_template_fields f
        WHERE f.group_id = v_grp.id;

        -- Для одиночных секций сразу получаем JSON и подставляем значения
        IF v_grp.del_from_id IS NULL AND v_grp.rep_from_id IS NULL THEN
            EXECUTE format('SELECT t.js FROM %I($1) t LIMIT 1', v_grp.source_func)
            INTO v_js
            USING p_param;

            UPDATE _xml_mappings m
            SET val = src.value
            FROM (
                SELECT key, value FROM _xml_session_vars
                UNION ALL
                SELECT j.key, j.value
                FROM json_each_text(COALESCE(v_js, '{}'::json)) j
                WHERE lower(j.key) NOT IN (SELECT lower(sv.key) FROM _xml_session_vars sv)
            ) src
            WHERE m.group_id = v_grp.id
              AND lower(m.json_key) = lower(src.key);
        END IF;
    END LOOP;

    -- Резолвим целевые node_id для всех полей
    UPDATE _xml_mappings
    SET target_node_id = public.xml_find_node(tag_path);

    WITH numbered AS (
        SELECT
            map_id,
            row_number() OVER (PARTITION BY group_id, target_node_id ORDER BY map_id) AS rn
        FROM _xml_mappings
    )
    UPDATE _xml_mappings m
    SET upd_order = n.rn
    FROM numbered n
    WHERE m.map_id = n.map_id;

    -- 3. Заполняем одиночные теги и атрибуты
    FOR v_ord IN
        SELECT DISTINCT upd_order
        FROM _xml_mappings
        WHERE delete_from_id IS NULL
          AND repeat_from_id IS NULL
          AND target_node_id IS NOT NULL
        ORDER BY upd_order
    LOOP
        UPDATE _xml_doc d
        SET content = CASE
            WHEN m.is_attr THEN
                public.xml_set_attr(d.content, m.attr_name, m.val)
            WHEN d.node_id = m.target_node_id
                 AND d.content ~ '^<[^!?](?:[^"''>]|"[^"]*"|''[^'']*'')*/>$' THEN
                CASE
                    WHEN COALESCE(m.val, '') <> '' THEN
                        (regexp_match(
                        sl.content,
                        '^(<[^\s/>]+(?:\s+[^\s=]+\s*=\s*(?:"[^"]*"|''[^'']*''))*)\s*/\s*>$',
                        's'
                        ))[1] || '>' || public.xml_escape_text(kv.value) || '</' || sl.tag_name || '>'
                    ELSE
                        d.content
                END
            WHEN d.content LIKE '<![CDATA[%' THEN
                '<![CDATA[' || replace(COALESCE(m.val, ''), ']]>', ']]]]><![CDATA[>') || ']]>'
            ELSE
                public.xml_escape_text(m.val)
        END
        FROM _xml_mappings m
        WHERE m.delete_from_id IS NULL
          AND m.repeat_from_id IS NULL
          AND m.upd_order = v_ord.upd_order
          AND (
              (m.is_attr AND d.node_id = m.target_node_id)
              OR (NOT m.is_attr AND d.node_id = m.target_node_id AND d.content ~ '^<[^!?](?:[^"''>]|"[^"]*"|''[^'']*'')*/>$')
              OR (NOT m.is_attr AND d.parent_id = m.target_node_id AND d.tag_name IS NULL AND NOT d.is_closing AND (d.content !~ '^<' OR d.content LIKE '<![CDATA[%'))
          );
    END LOOP;

    -- 4. Обрабатываем условные и повторяющиеся секции
    FOR v_grp IN
        SELECT DISTINCT source_func
        FROM _xml_mappings
        WHERE delete_from_id IS NOT NULL OR repeat_from_id IS NOT NULL
    LOOP
        DROP TABLE IF EXISTS _xml_rows;
        EXECUTE format('CREATE TEMP TABLE _xml_rows ON COMMIT DROP AS SELECT * FROM %I($1)', v_grp.source_func)
        USING p_param;

        IF NOT EXISTS (SELECT 1 FROM _xml_rows LIMIT 1) THEN
            -- Если данных нет — вырезаем секцию целиком
            FOR v_subgrp IN
                SELECT DISTINCT delete_from_id, delete_to_id
                FROM _xml_mappings
                WHERE source_func = v_grp.source_func
                  AND delete_from_id IS NOT NULL
            LOOP
                v_del_end := COALESCE(
                    v_subgrp.delete_to_id,
                    (SELECT end_id FROM _xml_doc WHERE node_id = v_subgrp.delete_from_id),
                    v_subgrp.delete_from_id
                );            

                DELETE FROM _xml_doc
                WHERE node_id BETWEEN v_subgrp.delete_from_id AND v_del_end;
            END LOOP;
        ELSE
            -- Если данные есть — клонируем шаблонную строку под каждую запись
            FOR v_subgrp IN
                SELECT DISTINCT group_id
                FROM _xml_mappings
                WHERE source_func = v_grp.source_func
                  AND repeat_from_id IS NOT NULL
                ORDER BY group_id
            LOOP
                PERFORM public.xml_clone_subtree(v_subgrp.group_id);
            END LOOP;
        END IF;
    END LOOP;

    -- 5. Собираем готовый XML-документ
    RETURN (
        SELECT string_agg(content, '' ORDER BY node_id)
        FROM _xml_doc
    );
END;
$$;
