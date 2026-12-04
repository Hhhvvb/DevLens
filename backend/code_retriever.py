import chromadb

from sentence_transformers import SentenceTransformer, CrossEncoder
from build_index import COLLECTION_NAME
from repo_context import CodeChunk, search_code_chunks
from hybrid_retrieval import fuse_rankings
from collections import deque

class CodeRetriever:
    def __init__(self, collection_name: str = COLLECTION_NAME):
        self.client = chromadb.HttpClient(
            host="127.0.0.1",
            port=8001,
        )

        self.collection = self.client.get_collection(name=collection_name, embedding_function=None)

        if self.collection.count() == 0:
            raise RuntimeError("索引中没有源码片段，请先运行 build_index.py 建立索引。")

        print("正在加载 embedding 模型...")

        self.embedding_model = SentenceTransformer(
            "intfloat/multilingual-e5-small",
            device="cpu",
        )

        print("正在加载 reranker 模型...")

        self.reranker = CrossEncoder(
            "cross-encoder/mmarco-mMiniLMv2-L12-H384-v1",
            device="cpu",
            max_length=512,
        )

    def search(
        self,
        question: str,
        top_k: int = 3,
        *,
        collection_name: str | None = None,
        collection_names: list[str] | None = None,
    ) -> list[CodeChunk]:
        question = question.strip()

        if not question:
            raise ValueError("问题不能为空。")

        if top_k <= 0:
            raise ValueError("top_k 必须大于 0")

        if collection_name is not None and collection_names is not None:
            raise ValueError("不能同时指定单个集合和集合列表。")

        if collection_names is None:
            names = [collection_name]
        else:
            names = list(dict.fromkeys(collection_names))

        if not names:
            return []

        query_text = f"query: {question}"

        token_ids = self.embedding_model.tokenizer.encode(
            query_text,
            truncation=False,
        )

        if len(token_ids) > self.embedding_model.max_seq_length:
            raise ValueError("问题超过模型输入长度，请缩短后重试。")

        query_embeddings = self.embedding_model.encode(
            [query_text],
            normalize_embeddings=True,
        ).tolist()

        candidate_count = max(6, top_k)
        rankings: list[list[CodeChunk]] = []

        for name in names:
            chunks = self._collect_candidates(
                question=question,
                query_embedding=query_embeddings,
                candidate_count=candidate_count,
                collection_name=name,
            )
            rankings.append(chunks)

        merged_limit = sum(len(ranking) for ranking in rankings)

        if merged_limit == 0:
            return []

        candidates = fuse_rankings(
            rankings,
            top_k=merged_limit,
        )

        return self._rerank_candidates(
            question=question,
            candidates=candidates,
            top_k=top_k,
        )

    def _rerank_candidates(
        self,
        question: str,
        candidates: list[CodeChunk],
        top_k: int,
    ) -> list[CodeChunk]:
        if not candidates:
            return []

        pairs: list[tuple[str, str]] = []
        candidate_ranges: list[tuple[int, int]] = []

        for chunk in candidates:
            start = len(pairs)

            passages = self._make_rerank_passages(
                question=question,
                chunk=chunk,
            )

            for passage in passages:
                pairs.append((question, passage))

            candidate_ranges.append((start, len(pairs)))

        scores = self.reranker.predict(
            pairs,
            batch_size=2,
            show_progress_bar=False,
        )

        best_scores: list[float] = []

        for start, end in candidate_ranges:
            best_scores.append(
                float(max(scores[start:end]))
            )

        ranked_results = sorted(
            zip(candidates, best_scores),
            key=lambda item: item[1],
            reverse=True,
        )

        selected_chunks = []

        for chunk, score in ranked_results[:top_k]:
            selected_chunks.append(chunk)

        return selected_chunks

    def _collect_candidates(
        self,
        question: str,
        query_embedding: list[list[float]],
        candidate_count: int,
        collection_name: str | None,
    ) -> list[CodeChunk]:
        collection = self.collection

        if collection_name is not None:
            collection = self.client.get_collection(
                name=collection_name,
                embedding_function=None,
            )

        count = collection.count()

        if count == 0:
            raise RuntimeError("索引为空，请重新建立索引。")

        result = collection.query(
            query_embeddings=query_embedding,
            n_results=min(candidate_count, count),
            include=["documents", "metadatas"],
        )

        vector_chunks = []

        for document, metadata in zip(
            result["documents"][0],
            result["metadatas"][0],
        ):
            vector_chunks.append(
                CodeChunk(
                    path=metadata["path"],
                    start_line=metadata["start_line"],
                    end_line=metadata["end_line"],
                    content=document,
                    page_number=metadata.get("page_number"),
                    source_kind=metadata.get("source_kind", "code"),
                )
            )

        stored = collection.get(
            include=["documents", "metadatas"],
        )

        index_chunks = []

        for document, metadata in zip(
            stored["documents"],
            stored["metadatas"],
        ):
            index_chunks.append(
                CodeChunk(
                    path=metadata["path"],
                    start_line=metadata["start_line"],
                    end_line=metadata["end_line"],
                    content=document,
                    page_number=metadata.get("page_number"),
                    source_kind=metadata.get("source_kind", "code"),
                )
            )

        keyword_chunks = search_code_chunks(
            question,
            top_k=candidate_count,
            chunks=index_chunks,
        )

        merged_limit = len(keyword_chunks) + len(vector_chunks)

        if merged_limit == 0:
            return []

        return fuse_rankings(
            [keyword_chunks, vector_chunks],
            top_k=merged_limit,
        )

    def _make_rerank_passages(
        self,
        question: str,
        chunk: CodeChunk,
    ) -> list[str]:
        pending = deque([chunk.content])
        passages: list[str] = []

        while pending:
            content = pending.popleft()
            passage = f"{chunk.path}\n{content}"

            token_ids = self.reranker.tokenizer.encode(
                question,
                passage,
                truncation=False,
            )

            if len(token_ids) <= self.reranker.max_seq_length:
                passages.append(passage)

                if len(passages) > 32:
                    raise ValueError(
                        "问题过长，片段需要过多次重排，请缩短问题。"
                    )

                continue

            if len(content) <= 1:
                raise ValueError(
                    "问题或文件路径过长，无法为重排保留正文空间。"
                )

            middle = len(content) // 2
            overlap = min(32, len(content) // 8)

            left = content[:middle + overlap]
            right = content[middle - overlap:]

            pending.appendleft(right)
            pending.appendleft(left)

        return passages
