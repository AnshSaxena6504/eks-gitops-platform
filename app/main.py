from fastapi import FastAPI

app = FastAPI(title="gitops-demo")


@app.get("/health")
async def health():
    return {"status": "ok"}
