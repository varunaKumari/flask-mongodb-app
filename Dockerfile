FROM python:3.12-slim

# Prevent Python from writing .pyc files and flush logs immediately
# so `kubectl logs` shows output in real time.
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app

# Copy requirements first so Docker caches the dependency layer.
# Code changes in app.py won't force pip to re-download packages.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Copy only the application code.
COPY app.py .

# Run as a non-root user for better container security.
RUN useradd -m -u 1000 appuser
USER appuser

EXPOSE 5000

# Run with Gunicorn instead of Flask's development server.
CMD ["gunicorn", "--workers", "2", "--bind", "0.0.0.0:5000", "app:app"]
