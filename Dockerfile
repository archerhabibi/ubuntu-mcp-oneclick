FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app
RUN pip install --no-cache-dir "mcp[cli]>=1.26,<2" "uvicorn[standard]>=0.30,<1" "psutil>=5.9,<7"
COPY app ./app
RUN useradd --system --uid 10001 --no-create-home mcp
USER 10001:10001
EXPOSE 8000
CMD ["uvicorn", "app.server:app", "--host", "0.0.0.0", "--port", "8000"]
