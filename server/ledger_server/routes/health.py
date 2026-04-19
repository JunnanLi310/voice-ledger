from fastapi import APIRouter, Request

router = APIRouter()


@router.get("/health")
def health(request: Request) -> dict:
    return {
        "status": "ok",
        "version": "0.1.0",
        "llm": "loaded" if getattr(request.app.state, "llm_available", False) else "fallback",
    }
