from pathlib import Path

from document_parser import DocumentParser
from repo_context import CodeChunk, split_code_file
from source_archive import ( MAX_CHUNKS, MAX_FILE_BYTES, load_zip_code_chunks, )

DOCUMENT_SUFFIXES = {
    ".pdf",
    ".png", ".jpg", ".jpeg", ".tif", ".tiff",
    ".bmp", ".webp", ".gif",
    ".docx", ".pptx", ".xlsx",
}

class SourceImportParser:
    def __init__(self):
        self._document_parser: DocumentParser | None = None

    def parse_chunks(self, file_path: Path) -> list[CodeChunk]:
        if not file_path.is_file():
            raise ValueError("上传的文件不存在。")

        suffix = file_path.suffix.lower()

        if suffix == ".zip":
            chunks = load_zip_code_chunks(file_path)
        elif suffix in DOCUMENT_SUFFIXES:
            if self._document_parser is None:
                self._document_parser = DocumentParser()

            chunks = self._document_parser.parse_chunks(file_path)
        else:
            if file_path.stat().st_size > MAX_FILE_BYTES:
                raise ValueError("单个源码或纯文本文件不能超过 256 KiB。")

            try:
                content = file_path.read_text(encoding="utf-8-sig")
            except UnicodeDecodeError as error:
                raise ValueError(
                    "文件无法作为 UTF-8 文本读取，且暂不支持该文档格式。"
                ) from error

            if not content.strip() or "\x00" in content:
                raise ValueError("文件为空或包含无法索引的二进制内容。")

            chunks = split_code_file(
                path=file_path.name,
                content=content,
                source_kind=(
                    "document"
                    if suffix in {".txt", ".text"}
                    else "code"
                ),
            )

        if not chunks:
            raise ValueError("文件中没有可用于索引的内容。")

        if len(chunks) > MAX_CHUNKS:
            raise ValueError("文件产生的片段数量超过限制。")

        return chunks
