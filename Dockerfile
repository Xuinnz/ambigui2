# Browser build of ambigui2, served by nginx. Deployed to Cloud Run (see deploy/README.md).
#
#   docker build -t ambigui2-web .
#   docker run --rm -p 8080:8080 ambigui2-web     # then open http://localhost:8080

# ── Stage 1: compile raylib for the web, then the game ───────────────────────
FROM emscripten/emsdk:6.0.1 AS build

ARG ZIG_VERSION=0.15.2
ARG ZIG_SHA256=02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239
ARG RAYLIB_VERSION=6.0
ARG RAYLIB_SHA256=2b3ee1e2120c7a0796b33062c7e9a694dd8a8caa56a96319ac8c8ecf54a90d0b

RUN curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/${ZIG_VERSION}/zig-x86_64-linux-${ZIG_VERSION}.tar.xz" \
 && echo "${ZIG_SHA256}  /tmp/zig.tar.xz" | sha256sum -c - \
 && mkdir -p /opt/zig && tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 \
 && rm /tmp/zig.tar.xz
ENV PATH="/opt/zig:${PATH}"

# raylib for PLATFORM_WEB, placed where build.zig expects it (libs/wasm).
RUN curl -fsSL -o /tmp/raylib.tar.gz "https://github.com/raysan5/raylib/archive/refs/tags/${RAYLIB_VERSION}.tar.gz" \
 && echo "${RAYLIB_SHA256}  /tmp/raylib.tar.gz" | sha256sum -c - \
 && mkdir -p /tmp/raylib && tar -xzf /tmp/raylib.tar.gz -C /tmp/raylib --strip-components=1 \
 && make -C /tmp/raylib/src PLATFORM=PLATFORM_WEB -j"$(nproc)" \
 && mkdir -p /src/libs/wasm/include \
 && cp /tmp/raylib/src/libraylib.web.a /src/libs/wasm/libraylib.a \
 && cp /tmp/raylib/src/raylib.h /src/libs/wasm/include/ \
 && rm -rf /tmp/raylib /tmp/raylib.tar.gz

WORKDIR /src
COPY . .
RUN zig build web -Ddesktop=false -Demcc=emcc

# ── Stage 2: static files only ────────────────────────────────────────────────
FROM nginxinc/nginx-unprivileged:1.31.7-alpine

COPY deploy/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /src/zig-out/web/ /usr/share/nginx/html/

# Cloud Run sends traffic to $PORT, which defaults to 8080.
EXPOSE 8080
