import logging
from contextlib import asynccontextmanager
from fastapi import FastAPI

from .config import get_settings
from .db import init_db, seed_defaults_if_empty
from .llm.mlx_runner import MLXRunner, FakeLLMRunner
from .llm.service import LLMService
from .routes import health, accounts, categories, entries, parse, fx, holdings, stock_prices, export


logger = logging.getLogger("ledger_server")


@asynccontextmanager
async def _lifespan(app: FastAPI):
    """启动时加载 MLX 模型到 app.state。测试可以覆盖 app.state.llm_service 绕过真实加载。"""
    settings = get_settings()
    init_db(settings.db_path)
    # M5c: 生产首装 seed 默认分类（仅在空表时触发；测试绕过 lifespan 不会受影响）
    seed_defaults_if_empty(settings.db_path)

    llm_available = False
    try:
        runner = MLXRunner(settings.mlx_model)
        llm_available = True
        logger.info("MLX model loaded: %s", settings.mlx_model)
    except Exception as e:
        logger.warning("MLX model load failed (%s); /parse will return status=failed", e)
        runner = FakeLLMRunner(default_response="")

    app.state.llm_service = LLMService(runner=runner)
    app.state.llm_available = llm_available

    yield


def create_app() -> FastAPI:
    settings = get_settings()
    init_db(settings.db_path)

    app = FastAPI(title="Voice-Ledger Server", version="0.1.0", lifespan=_lifespan)
    # tests that bypass lifespan will override these later
    app.state.llm_available = False
    app.include_router(health.router)
    app.include_router(accounts.router)
    app.include_router(categories.router)
    app.include_router(entries.router)
    app.include_router(parse.router)
    app.include_router(fx.router)
    app.include_router(holdings.router)
    app.include_router(stock_prices.router)
    app.include_router(export.router)
    return app


app = create_app()
