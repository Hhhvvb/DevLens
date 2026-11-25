from dataclasses import dataclass
from pathlib import Path
from repo_context import CodeChunk, split_code_file

from docling.datamodel.base_models import ConversionStatus, InputFormat
from docling.datamodel.pipeline_options import OcrMacOptions, PdfPipelineOptions
from docling.document_converter import ( DocumentConverter, ImageFormatOption, PdfFormatOption, )

MAX_DOCUMENT_BYTES = 50 * 1024 * 1024
MAX_DOCUMENT_PAGES = 100

@dataclass(frozen=True)
class DocumentSection:
    file_name: str
    page_number: int | None
    content: str

class DocumentParser:
    def __init__(self):
        options = PdfPipelineOptions()
        options.do_ocr = True
        options.ocr_options = OcrMacOptions(
            lang=["zh-Hans", "en-US"],
        )
        options.document_timeout = 120

        self.converter = DocumentConverter(
            format_options={
                InputFormat.PDF: PdfFormatOption(
                    pipeline_options=options,
                ),
                InputFormat.IMAGE: ImageFormatOption(
                    pipeline_options=options,
                ),
            },
        )

    def parse(self, file_path: Path) -> list[DocumentSection]:
        if not file_path.is_file():
            raise ValueError("待解析的文件不存在。")

        result = self.converter.convert(
            file_path,
            max_num_pages=MAX_DOCUMENT_PAGES,
            max_file_size=MAX_DOCUMENT_BYTES,
        )

        if result.status != ConversionStatus.SUCCESS:
            raise RuntimeError("文档未完整解析，请检查文件后重试。")

        document = result.document
        sections: list[DocumentSection] = []

        if document.pages:
            for page_number in sorted(document.pages):
                content = document.export_to_markdown(
                    page_no=page_number,
                    image_placeholder="",
                ).strip()

                if content:
                    sections.append(
                        DocumentSection(
                            file_name=file_path.name,
                            page_number=page_number,
                            content=content,
                        )
                    )
        else:
            content = document.export_to_markdown(
                image_placeholder="",
            ).strip()

            if content:
                sections.append(
                    DocumentSection(
                        file_name=file_path.name,
                        page_number=None,
                        content=content,
                    )
                )

        if not sections:
            raise ValueError("文件中未提取到可用的文字内容。")

        return sections

    def parse_chunks(self, file_path: Path) -> list[CodeChunk]:
        sections = self.parse(file_path)
        chunks: list[CodeChunk] = []

        for section in sections:
            page_chunks = split_code_file(
                path=section.file_name,
                content=section.content,
                page_number=section.page_number,
                source_kind="document",
            )
            chunks.extend(page_chunks)

        return chunks
