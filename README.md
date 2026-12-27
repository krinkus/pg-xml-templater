# pg-xml-templater

![PostgreSQL Tests](https://github.com/krinkus/pg-xml-templater/actions/workflows/test.yml/badge.svg)

**[English](#english)** | **[Русский](#русский)**

---

## English

A declarative template engine and generator for complex nested XML documents written in pure **PL/pgSQL** (zero external C-extensions, XSLT, or `libxml2` DOM/XPath processing overhead — preserves original formatting and namespaces).

### Why this project?

When integrating with external systems (HL7 CDA / healthcare, EDI, banking gateways, government APIs), you often need to generate large, deeply nested XML documents adhering to strict XSD schemas.

Standard PostgreSQL XML functions (`xmlelement`, `xmlagg`) force you to hardcode the entire tag hierarchy inside SQL queries — meaning every minor schema update requires rewriting and redeploying database code.

**`pg-xml-templater`** solves this declaratively:
1. Store a **reference XML template** in the `xml_templates` table.
2. Configure XPath-like tag and `@attribute` mappings in metadata tables.
3. Supply data via standard SQL/PLpgSQL functions returning rows as `json`.

### Key Features

* **Zero Dependencies**: Runs on any PostgreSQL instance (including managed cloud databases like AWS RDS or Yandex Managed PostgreSQL) where C-extensions or `plpython3u` are restricted.
* **Namespace-agnostic (`xmlns`)**: Parses tag structures directly without cumbersome namespace array boilerplate.
* **Attributes, Empty & Self-Closing Tags**:
  * Paths like `Document\Header\@docDate` update existing single- or double-quoted attributes while keeping quote style, or append missing attributes when a non-empty value is passed;
  * Paths like `Document\Header\Comment` populate empty tags (`<Comment></Comment>`);
  * Self-closing tags (`<Note />`) automatically expand to `<Note>value</Note>` when a value is provided, while untouched ones (`<EmptyFlag />`) remain intact.
* **Automatic XML Escaping**: Special characters (`&`, `<`, `>`, `"`, `'`) are safely escaped before substitution.
* **Dynamic Subtree Cloning (`repeat_from` / `repeat_to`)**: Clones entire XML subtrees (e.g., table rows or `entry` blocks) for each row returned by the data source function.
* **Conditional Section Removal (`delete_from` / `delete_to`)**: Automatically strips target sections if the data source returns an empty result set to maintain XSD validity.
* **Session Variables (`_xml_session_vars`)**: Allows session-level overrides and environment context injection.
* **CDATA, Comments & Special Constructs**: Tokenizes `<![CDATA[...]]>`, multi-line comments (`<!--...-->`), `DOCTYPE`, and processing instructions (`<?...?>`) intact without breaking tag nesting or overwriting comments.

### Path Syntax (`xml_path`)

* `Document\Header\Supplier` — targets text content of `<Supplier>`.
* `Document\Items\Table\Row[2]\Cell[1]` — targets by 1-based positional index among sibling tags with the same name.
* `Document\Header\@docNumber` — targets the `docNumber` attribute of `<Header>`.

### Project Structure

- `schema.sql` — DDL for metadata tables (`xml_templates`, `xml_template_groups`, `xml_template_fields`).
- `functions.sql` — core rendering engine (`xml_escape_text`, `xml_set_attr`, `xml_parse_nodes`, `xml_find_node`, `xml_clone_subtree`, `xml_render_template`).
- `demo.sql` — waybill generation example and edge-case integration tests.
- `.github/workflows/test.yml` — CI integration tests running against live PostgreSQL via GitHub Actions.

### Quick Start

```bash
psql -U postgres -d your_db -f schema.sql
psql -U postgres -d your_db -f functions.sql
psql -U postgres -d your_db -f demo.sql
```

Render a document in SQL:

```sql
-- 1  = template ID from xml_templates (p_template_id)
-- 42 = document/entity ID passed into data source functions (p_param)
SELECT public.xml_render_template(1, 42);
```

---

## Русский

Декларативный шаблонизатор и генератор сложных XML-документов на чистом **PL/pgSQL** (без внешних C-расширений, XSLT и DOM/XPath-обработки через `libxml2` — полностью сохраняет исходное форматирование и пространства имён).

### Зачем нужен этот проект

При интеграции с внешними системами (ЕГИСЗ / HL7 CDA, ЭДО, банковские шлюзы, госуслуги) часто требуется формировать объёмные вложенные XML-документы по строгим XSD-схемам.

Стандартные средства PostgreSQL (`xmlelement`, `xmlagg`) заставляют описывать всю иерархию тегов прямо в коде SQL-запроса: при каждом обновлении схемы документа приходится переписывать и перекомпилировать функции.

**`pg-xml-templater`** решает эту задачу декларативно:
1. В таблицу `xml_templates` загружается **эталонный XML-шаблон** документа.
2. В таблицах метаданных задаются XPath-подобные пути к тегам и `@атрибутам`.
3. Источниками данных выступают обычные SQL/PLpgSQL-функции, возвращающие строки в формате `json`.

### Ключевые возможности

* **Zero Dependencies**: работает на любом инстансе PostgreSQL (включая облачные managed-базы), где недоступны C-расширения или `plpython3u`.
* **Устойчивость к `xmlns`**: парсер работает со структурой тегов напрямую и не требует громоздкой передачи пространств имён на каждый запрос.
* **Поддержка атрибутов, пустых и самозакрывающихся тегов**:
  * пути вида `Document\Header\@docDate` обновляют существующие атрибуты (в одинарных или двойных кавычках с сохранением стиля) либо добавляют отсутствующие, если передано непустое значение;
  * пути вида `Document\Header\Comment` заполняют текстовое содержимое даже изначально пустых тегов `<Comment></Comment>`;
  * самозакрывающиеся теги вида `<Note />` автоматически раскрываются в `<Note>текст</Note>` при наличии значения и остаются нетронутыми `<EmptyFlag />`, если значение не передано.
* **Автоматическое XML-экранирование**: спецсимволы (`&`, `<`, `>`, `"`, `'`) безопасно экранируются перед вставкой.
* **Динамическое размножение списков (`repeat_from` / `repeat_to`)**: клонирует целые поддеревья XML (например, строки таблицы или секции `entry`) под каждую строку, возвращённую функцией-источником.
* **Условное удаление пустых секций (`delete_from` / `delete_to`)**: если функция-источник вернула пустой набор данных, целевая секция автоматически вырезается из документа, чтобы не нарушать XSD-валидацию.
* **Сессионные переменные (`_xml_session_vars`)**: позволяют переопределять любые поля или передавать контекст окружения на уровне сессии БД.
* **Поддержка `CDATA`, комментариев и спецконструкций**: корректно обрабатывает секции `<![CDATA[...]]>`, многострочные комментарии (`<!--...-->`), `DOCTYPE` и инструкции `<?...?>`, не нарушая вложенность тегов и не затирая комментарии внутри узлов.

### Синтаксис путей (`xml_path`)

* `Document\Header\Supplier` — обращение к текстовому содержимому тега `<Supplier>`.
* `Document\Items\Table\Row[2]\Cell[1]` — обращение по порядковому индексу среди одноимённых соседних тегов (нумерация с `1`).
* `Document\Header\@docNumber` — обращение к атрибуту `docNumber` тега `<Header>`.

### Структура проекта

* `schema.sql` — DDL таблиц метаданных (`xml_templates`, `xml_template_groups`, `xml_template_fields`).
* `functions.sql` — ядро движка (`xml_escape_text`, `xml_set_attr`, `xml_parse_nodes`, `xml_find_node`, `xml_clone_subtree`, `xml_render_template`).
* `demo.sql` — демонстрационный пример генерации товарной накладной с автопроверками.
* `.github/workflows/test.yml` — интеграционные тесты на живом PostgreSQL через GitHub Actions.

### Быстрый старт

```bash
psql -U postgres -d your_db -f schema.sql
psql -U postgres -d your_db -f functions.sql
psql -U postgres -d your_db -f demo.sql
```

Вызов генерации в коде:

```sql
-- 1  = ID шаблона из таблицы xml_templates (p_template_id)
-- 42 = ID документа/сущности, передаваемый в функции-источники данных (p_param)
SELECT public.xml_render_template(1, 42);
```
