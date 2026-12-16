# ╔═════════════════════════════════════════════════════╗
# ║                       SETUP                         ║
# ╚═════════════════════════════════════════════════════╝
# GLOBAL
  ARG APP_UID=1000 \
      APP_GID=1000 \
      APP_GO_VERSION=0

# APP
  ARG BUILD_SRC=https://github.com/openbao/openbao.git \
      BUILD_ROOT=/go/openbao \
      BUILD_BIN=/bao \
      BUILD_UI_IMAGE="20-alpine"

# :: FOREIGN IMAGES
  FROM 11notes/util AS util
  FROM 11notes/distroless AS distroless
  FROM 11notes/distroless:localhealth AS distroless-localhealth


# ╔═════════════════════════════════════════════════════╗
# ║                      SOURCE                         ║
# ╚═════════════════════════════════════════════════════╝
  FROM alpine/git AS source
  ARG BUILD_SRC \
      BUILD_ROOT \
      APP_VERSION
  COPY --from=util / /

  RUN set -ex; \
    mkdir -p ${BUILD_ROOT}; \
    eleven git clone ${BUILD_SRC} ${APP_VERSION} ${BUILD_ROOT};


# ╔═════════════════════════════════════════════════════╗
# ║                       BUILD                         ║
# ╚═════════════════════════════════════════════════════╝
# :: UI
  FROM node:${BUILD_UI_IMAGE} AS ui
  ARG BUILD_ROOT
  COPY --from=source ${BUILD_ROOT} ${BUILD_ROOT}
  COPY --from=util / /

  RUN set -ex; \
    apk --no-cache --update add \
      make \
      pnpm;

  RUN set -ex; \
    eleven cve prepare;

  RUN set -ex; \
    eleven cve node ${BUILD_ROOT}/ui;

  RUN set -ex; \
    cd ${BUILD_ROOT}; \
    make static-dist;


# :: OPENBAO
  FROM 11notes/go:${APP_GO_VERSION} AS build
  ARG APP_VERSION \
      APP_ROOT \
      APP_UID \
      APP_GID \
      BUILD_SRC \
      BUILD_ROOT \
      BUILD_BIN
  COPY --from=ui ${BUILD_ROOT} ${BUILD_ROOT}

  RUN set -ex; \
    cd ${BUILD_ROOT}; \
    go build \
      -tags ui \
      -trimpath \
      -ldflags "-s -w" \
      -o ${BUILD_BIN} .;

  RUN set -ex; \
    eleven distroless ${BUILD_BIN};


# :: FILE SYSTEM
  FROM alpine AS file-system
  ARG APP_ROOT

  RUN set -ex; \
    mkdir -p /distroless${APP_ROOT}/etc; \
    mkdir -p /distroless${APP_ROOT}/var; \
    cat > /distroless${APP_ROOT}/etc/config.hcl <<'EOF'
ui = true
disable_mlock = true

storage "raft" {
  path = "/openbao/var"
  node_id = "openbao"
}

listener "tcp" {
  address = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_disable = true
}

api_addr = "http://127.0.0.1:8200"
cluster_addr = "http://127.0.0.1:8201"
EOF


# ╔═════════════════════════════════════════════════════╗
# ║                       IMAGE                         ║
# ╚═════════════════════════════════════════════════════╝
# :: HEADER
  FROM scratch

  # :: default arguments
    ARG TARGETPLATFORM \
        TARGETOS \
        TARGETARCH \
        TARGETVARIANT \
        APP_IMAGE \
        APP_NAME \
        APP_VERSION \
        APP_ROOT \
        APP_UID \
        APP_GID \
        APP_NO_CACHE

  # :: default environment
    ENV APP_IMAGE=${APP_IMAGE} \
        APP_NAME=${APP_NAME} \
        APP_VERSION=${APP_VERSION} \
        APP_ROOT=${APP_ROOT}

  # :: multi-stage
    COPY --from=distroless / /
    COPY --from=distroless-localhealth / /
    COPY --from=build /distroless/ /
    COPY --from=file-system --chown=${APP_UID}:${APP_GID} /distroless/ /

# :: PERSISTENT DATA
  VOLUME ["${APP_ROOT}/var"]

# :: MONITORING
  HEALTHCHECK --interval=5s --timeout=2s --start-period=5s \
    CMD ["/usr/local/bin/localhealth", "http://127.0.0.1:8200/v1/sys/health?standbyok=true&sealedcode=200&uninitcode=200"]

# :: EXECUTE
  USER ${APP_UID}:${APP_GID}
  ENTRYPOINT ["/usr/local/bin/bao"]
  CMD ["server", "-config=/openbao/etc"]