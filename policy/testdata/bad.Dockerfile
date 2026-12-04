# On purpose, this file breaks every rule in policy/dockerfile.rego.
# It is only used to check that the rules really fail. Never build it.
FROM python
ADD https://example.com/app.tar.gz /app/
ENV API_TOKEN=not-a-real-token
CMD ["python", "app.py"]
