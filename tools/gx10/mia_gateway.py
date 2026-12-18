"""Expose the GX10 model IDs and Mediaware on Mia's production port."""

import json

import httpx
from llm_media_bridge.asgi import MediaMiddleware
from resolve_media import MODELS, resolve
from starlette.requests import Request
from starlette.responses import JSONResponse, StreamingResponse
from starlette.routing import Router

MODEL, ALIAS = MODELS
UPSTREAM = "http://127.0.0.1:18000"
READ_PATHS = {"/health", "/metrics", "/v1/models", f"/v1/models/{MODEL}", f"/v1/models/{ALIAS}"}
WRITE_PATHS = {"/v1/chat/completions", "/v1/messages", "/v1/messages/count_tokens"}


async def forward(scope, receive, send):
    if scope["type"] != "http":
        return await Router()(scope, receive, send)
    request = Request(scope, receive)
    path = request.url.path
    listing = request.method == "GET" and path.startswith("/v1/models")
    if request.method == "GET" and path in READ_PATHS:
        data = None
    elif request.method == "POST" and path in WRITE_PATHS:
        try:
            data = await request.json()
        except ValueError:
            return await JSONResponse({"error": {"message": "Expected JSON"}}, 400)(scope, receive, send)
        if not isinstance(data, dict) or data.get("model") not in (MODEL, ALIAS):
            return await JSONResponse({"error": {"message": "Unknown model"}}, 400)(scope, receive, send)
    else:
        return await JSONResponse({"error": {"message": "Unknown endpoint"}}, 404)(scope, receive, send)

    headers = {key: request.headers[key] for key in (
        "authorization", "x-api-key", "anthropic-version", "anthropic-beta", "x-request-id",
    ) if key in request.headers}
    async with httpx.AsyncClient(base_url=UPSTREAM, timeout=httpx.Timeout(300, connect=3), trust_env=False) as client:
        outgoing = client.build_request(
            request.method, "/v1/models" if listing else path, json=data,
            headers=headers, params=request.query_params,
        )
        try:
            reply = await client.send(outgoing, stream=True)
        except httpx.RequestError:
            return await JSONResponse({"error": {"message": "Mia engine unavailable"}}, 502)(scope, receive, send)
        try:
            if listing and reply.is_success:
                catalog = json.loads(await reply.aread())
                items = catalog.get("data", [])
                if path == "/v1/models":
                    return await JSONResponse(catalog)(scope, receive, send)
                wanted = path.rsplit("/", 1)[-1]
                for item in items:
                    if item.get("id") == wanted:
                        return await JSONResponse(item)(scope, receive, send)
                return await JSONResponse({"error": {"message": f"Unknown model: {wanted}"}}, 404)(scope, receive, send)
            keep = {key: reply.headers[key] for key in (
                "content-type", "retry-after", "x-request-id",
            ) if key in reply.headers}
            response = StreamingResponse(reply.aiter_bytes(), status_code=reply.status_code, headers=keep)
            await response(scope, receive, send)
        finally:
            await reply.aclose()


app = MediaMiddleware(forward, resolve=resolve)
