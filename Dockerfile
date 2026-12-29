FROM python:3.12-slim

# No .pyc files, and show logs right away
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app

# Install dependencies first so they stay cached
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .

# Don't run as root
RUN useradd -m -u 1000 appuser
USER appuser

EXPOSE 5000

# Gunicorn instead of the Flask dev server
CMD ["gunicorn", "--workers", "2", "--bind", "0.0.0.0:5000", "app:app"]