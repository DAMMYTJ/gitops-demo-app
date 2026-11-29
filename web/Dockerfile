# Unprivileged nginx: runs as a normal user and listens on port 8080
FROM nginxinc/nginx-unprivileged:1.31.7-alpine

# Install the latest Alpine security patches, then go back to the nginx user
USER root
RUN apk upgrade --no-cache
USER 101

COPY index.html /usr/share/nginx/html/index.html

EXPOSE 8080
