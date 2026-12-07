FROM python:3.13-slim

ENV PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1
WORKDIR /app

COPY requirements.txt .
RUN pip install -r requirements.txt

# CA bundle for RDS, so the app verifies the database's TLS certificate (IAM auth requires TLS anyway).
# Published by AWS: https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.SSL.html
RUN python -c "import urllib.request as u; u.urlretrieve('https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem', '/app/rds-global-bundle.pem')" \
    && chmod 644 /app/rds-global-bundle.pem \
    && grep -c 'BEGIN CERTIFICATE' /app/rds-global-bundle.pem

COPY main.py .
COPY static ./static

# Non-root user
RUN useradd --uid 10001 --no-create-home appuser
USER 10001

EXPOSE 8080
CMD ["python", "main.py"]
