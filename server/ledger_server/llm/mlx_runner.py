"""LLM 运行时：抽象 + 真实 MLX 实现 + 测试 Fake。"""
from __future__ import annotations

import threading
import time
from typing import Protocol, runtime_checkable


@runtime_checkable
class LLMRunner(Protocol):
    """最小接口：接 prompt 出 text。无状态、单次调用。"""

    def generate(self, prompt: str, max_tokens: int = 512) -> str:
        ...

    def generate_chat(
        self,
        messages: list[dict],
        tools: list[dict] | None = None,
        max_tokens: int = 512,
    ) -> str:
        """M5e：多轮对话式调用，支持 tool calling。返回 assistant 的回复内容（含 <tool_call> 标签或最终 JSON）。"""
        ...

    @property
    def model_id(self) -> str:
        ...


class MLXRunner:
    """真实 MLX VLM 实现（走 text-only 路径，不传 image）。加载较慢，构造完放应用 state 里常驻。

    注：mlx-vlm 的 API 在版本间有变化。实现按当前主流版本（0.x）编写；
    如遇签名不匹配，实现者可按当前版本适配（import 和 generate 参数名调整）。
    """

    def __init__(self, model_id: str) -> None:
        # 延迟导入，让非 Darwin 平台仍能 import 本文件（测试跑 Fake 时）
        from mlx_vlm import load

        self._model_id = model_id
        self._lock = threading.Lock()
        self._model, self._processor = load(model_id)
        # config 一般可以从 model.config 或 load_config(model_id) 拿
        try:
            from mlx_vlm.utils import load_config
            self._config = load_config(model_id)
        except Exception:
            self._config = getattr(self._model, "config", None)

    @property
    def model_id(self) -> str:
        return self._model_id

    def generate(self, prompt: str, max_tokens: int = 512) -> str:
        from mlx_vlm import generate
        from mlx_vlm.prompt_utils import apply_chat_template

        messages = [{"role": "user", "content": prompt}]
        formatted: str
        try:
            formatted = apply_chat_template(
                self._processor, self._config, messages, num_images=0,
                enable_thinking=False,
            )
        except TypeError:
            try:
                formatted = apply_chat_template(
                    self._processor, self._config, messages, num_images=0,
                )
            except TypeError:
                try:
                    formatted = self._processor.tokenizer.apply_chat_template(
                        messages, tokenize=False, add_generation_prompt=True,
                        enable_thinking=False,
                    )
                except TypeError:
                    formatted = self._processor.tokenizer.apply_chat_template(
                        messages, tokenize=False, add_generation_prompt=True,
                    )

        with self._lock:
            t0 = time.time()
            output = generate(
                self._model,
                self._processor,
                formatted,
                image=None,
                max_tokens=max_tokens,
                verbose=False,
            )
            _elapsed_ms = int((time.time() - t0) * 1000)

        if isinstance(output, str):
            return output
        return getattr(output, "text", str(output))

    def generate_chat(
        self,
        messages: list[dict],
        tools: list[dict] | None = None,
        max_tokens: int = 512,
    ) -> str:
        """M5e: 多轮调用 + tool schema。用 Qwen chat template 格式化后调 mlx-vlm。"""
        from mlx_vlm import generate
        from mlx_vlm.prompt_utils import apply_chat_template

        formatted: str
        try:
            formatted = apply_chat_template(
                self._processor, self._config, messages, num_images=0,
                enable_thinking=False, tools=tools,
            )
        except TypeError:
            try:
                formatted = self._processor.tokenizer.apply_chat_template(
                    messages, tools=tools, tokenize=False,
                    add_generation_prompt=True, enable_thinking=False,
                )
            except TypeError:
                formatted = self._processor.tokenizer.apply_chat_template(
                    messages, tools=tools, tokenize=False,
                    add_generation_prompt=True,
                )

        with self._lock:
            t0 = time.time()
            output = generate(
                self._model, self._processor, formatted,
                image=None, max_tokens=max_tokens, verbose=False,
            )
            _elapsed_ms = int((time.time() - t0) * 1000)

        if isinstance(output, str):
            return output
        return getattr(output, "text", str(output))


class FakeLLMRunner:
    """测试用：预置 prompt→response 映射，或者"任意 prompt 返回固定 text"。

    M5e: chat_responses 按轮次返回 tool loop 测试的脚本化回复。
    """

    def __init__(self, responses: dict[str, str] | None = None,
                 default_response: str | None = None,
                 chat_responses: list[str] | None = None,
                 model_id: str = "fake-runner") -> None:
        self._responses = responses or {}
        self._default = default_response
        self._chat_responses = list(chat_responses) if chat_responses else None
        self._chat_index = 0
        self._model_id = model_id
        self.calls: list[str] = []
        self.chat_calls: list[list[dict]] = []

    @property
    def model_id(self) -> str:
        return self._model_id

    def generate(self, prompt: str, max_tokens: int = 512) -> str:
        self.calls.append(prompt)
        if prompt in self._responses:
            return self._responses[prompt]
        if self._default is not None:
            return self._default
        raise KeyError(f"FakeLLMRunner has no response for prompt: {prompt[:60]}...")

    def generate_chat(
        self,
        messages: list[dict],
        tools: list[dict] | None = None,
        max_tokens: int = 512,
    ) -> str:
        self.chat_calls.append(list(messages))
        # 优先用 chat_responses 脚本化列表
        if self._chat_responses is not None:
            if self._chat_index >= len(self._chat_responses):
                raise IndexError("FakeLLMRunner ran out of scripted chat responses")
            resp = self._chat_responses[self._chat_index]
            self._chat_index += 1
            return resp
        # 回退到 default_response
        if self._default is not None:
            return self._default
        raise KeyError("FakeLLMRunner has no chat response scripted")
