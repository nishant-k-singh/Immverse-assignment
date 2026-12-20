FROM python:3.12-slim

# Numeric UID/GID so kubelet can verify runAsNonRoot: true without name lookup.
RUN groupadd --system --gid 1000 app && useradd --system --uid 1000 --gid 1000 --home-dir /app app

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .
COPY migrations ./migrations
USER 1000:1000

ENV PYTHONUNBUFFERED=1
EXPOSE 8080

CMD ["python", "/app/app.py"]
