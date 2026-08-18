import re
from dataclasses import dataclass

HEADING_RE = re.compile(r"^(#{1,6})\s+(.+)$")


@dataclass
class Chunk:
    title: str
    content: str
    source: str


def chunk_by_headings(text: str, source: str) -> list[Chunk]:
    """把 Markdown 文档切成 '标题 + 内容' 的检索单元。

    - `# 文档标题` 作为总标题;
    - 每个 `## 小节` 生成一个 chunk,标题为 `文档标题 - 小节标题`;
    - 没有小节标题的内容归入文档标题下;
    - `>` 开头的行为元信息(更新日期/适用范围),不进入 chunk。
    """
    doc_title = ""
    sections: list[tuple[str, list[str]]] = []
    current_heading = ""
    current_lines: list[str] = []

    for line in text.splitlines():
        if line.startswith(">"):
            continue
        m = HEADING_RE.match(line)
        if m:
            level = len(m.group(1))
            heading = m.group(2).strip()
            if level == 1:
                doc_title = heading
                current_heading = ""
            else:
                if current_heading or current_lines:
                    sections.append((current_heading, current_lines))
                current_heading = heading
                current_lines = []
        else:
            if not doc_title and not current_heading and not current_lines:
                continue
            current_lines.append(line)

    if current_heading or current_lines:
        sections.append((current_heading, current_lines))

    chunks: list[Chunk] = []
    if not doc_title and not sections:
        return chunks

    base_title = doc_title or source
    for heading, lines in sections:
        body = "\n".join(lines).strip()
        if not body:
            continue
        title = f"{base_title} - {heading}" if heading else base_title
        chunks.append(Chunk(title=title, content=body, source=source))
    return chunks