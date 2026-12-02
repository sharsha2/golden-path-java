# syntax=docker/dockerfile:1

# ---------- Stage 1: build ----------
FROM maven:3.9-eclipse-temurin-26@sha256:b2c1ad85954592f9928e84327c65201f308ad9b5d8ed7d5b823717c97bf23fbb AS build
WORKDIR /src
# pom.xml first, on its own, so Docker caches the dependency download.
# Changing source code then does not re-download everything.
COPY pom.xml .
RUN mvn -B -q dependency:go-offline
COPY src ./src
RUN mvn -B -q package -DskipTests

# ---------- Stage 2: runtime ----------
# Distroless: a JRE and nothing else. No shell, no package manager, so there
# are no tools here for an attacker to use.
#
# Pinned by digest, not by tag, so nobody can swap the base image under us.
# Debian 13 rather than 12: the 12 base was behind on patches, and with no
# package manager you cannot fix that yourself - you change base image.
FROM gcr.io/distroless/java21-debian13:nonroot@sha256:128bd878463537eef7771b50fecf68faace9089f654a2d233f1c4f344e6817d9
WORKDIR /app
COPY --from=build /src/target/*.jar /app/app.jar
# A number, not a name. Kubernetes checks runAsNonRoot by UID and cannot
# resolve a username, so a name here can silently fail that check.
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/usr/bin/java", "-XX:MaxRAMPercentage=75", "-jar", "/app/app.jar"]
