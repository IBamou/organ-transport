FROM node:26-slim AS base
WORKDIR /app
COPY package.json package-lock.json ./
COPY packages/contracts/package.json packages/contracts/
COPY apps/simulator-api/package.json apps/simulator-api/
COPY apps/simulator-ui/package.json apps/simulator-ui/
COPY apps/monitor-api/package.json apps/monitor-api/
COPY apps/dashboard-ui/package.json apps/dashboard-ui/
RUN npm ci
COPY . .

FROM base AS api
USER node

FROM base AS web-build
ARG APP
WORKDIR /app/apps/${APP}
RUN npx vite build

FROM nginx:1.28-alpine AS web
ARG APP
COPY --from=web-build /app/apps/${APP}/dist /usr/share/nginx/html
