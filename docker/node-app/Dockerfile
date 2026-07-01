FROM node:22-alpine

# Build-time proxy arguments
ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG NO_PROXY
ARG http_proxy
ARG https_proxy
ARG no_proxy

# Set environment
ENV NODE_ENV=production

# Working directory
WORKDIR /usr/src/app

# Copy dependency manifests first
COPY package*.json ./

# Install production deps only (proxy args are used here)
RUN npm install --omit=dev --prefer-offline \
    && npm cache clean --force

# Copy application source
COPY app.js ./

# Create and switch to a non-root user
RUN addgroup -S tgrp && adduser -S tusr -G tgrp
USER tusr

# Document the port
EXPOSE 3000

# Start app
CMD ["node", "app.js"]
