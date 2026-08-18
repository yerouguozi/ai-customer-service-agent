from app.rag.chunking import chunk_by_headings


def test_chunk_by_headings_basic():
    text = """# 售后政策
> 更新日期:2026-08-18

## 七天无理由
7 天内可退。

## 质量问题
15 天内可换。
"""
    chunks = chunk_by_headings(text, source="售后.md")
    assert len(chunks) == 2
    assert chunks[0].title == "售后政策 - 七天无理由"
    assert "7 天内可退" in chunks[0].content
    assert chunks[1].title == "售后政策 - 质量问题"
    assert chunks[0].source == "售后.md"


def test_no_sections_keeps_doc_title():
    chunks = chunk_by_headings("# 简短文\n直接内容。", source="a.md")
    assert len(chunks) == 1
    assert chunks[0].title == "简短文"
    assert "直接内容" in chunks[0].content


def test_metadata_only_ignored():
    text = "# 空壳\n> 更新日期:2026-08-18\n> 适用范围:示例\n"
    assert chunk_by_headings(text, source="b.md") == []


def test_empty_doc():
    assert chunk_by_headings("", source="c.md") == []