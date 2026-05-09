FROM rust:1.95-alpine3.23

RUN apk add nginx build-base ncurses
RUN addgroup -g 1000 -S zach && adduser -D -u 1000 -G zach -s /bin/sh zach

WORKDIR /app

# docker build -f rust.dockerfile -t darp-rust .
# podman build -f rust.dockerfile -t darp-rust .