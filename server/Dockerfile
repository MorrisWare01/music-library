FROM golang:1.22-alpine AS build
ENV GOPROXY=https://goproxy.cn,direct
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY *.go ./
RUN CGO_ENABLED=0 go build -o /library .

FROM alpine:3.20
RUN apk add --no-cache ffmpeg
COPY --from=build /library /library
ENV MUSIC_ROOT=/music
EXPOSE 18473
ENTRYPOINT ["/library"]
