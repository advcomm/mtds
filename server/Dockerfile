# syntax=docker/dockerfile:1

FROM node:24-alpine AS deps
WORKDIR /app
RUN corepack enable
COPY package.json pnpm-workspace.yaml ./
COPY server/package.json ./server/
RUN pnpm install --filter @mtds/server... --frozen-lockfile=false

FROM deps AS build
COPY server ./server
WORKDIR /app/server
RUN pnpm run build

FROM node:24-alpine AS runtime
WORKDIR /app
ENV NODE_ENV=production
RUN corepack enable \
  && mkdir -p /run/mtds
COPY package.json pnpm-workspace.yaml ./
COPY server/package.json ./server/
COPY --from=deps /app/node_modules ./node_modules
COPY --from=deps /app/server/node_modules ./server/node_modules
COPY --from=build /app/server/dist ./server/dist
COPY server/migrations ./server/migrations
WORKDIR /app/server
# TCP remains for V1/dev; production V2 uses UDS only (MTDS_LISTEN_MODE=uds).
EXPOSE 8081
CMD ["node", "dist/index.js"]
