# Multi-stage build for the URDMS Core Server.  Build context = ../server (see docker-compose.prod.yml).
FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /src
COPY pom.xml .
RUN mvn -q -B dependency:go-offline
COPY src ./src
RUN mvn -q -B package -DskipTests

FROM eclipse-temurin:21-jre
RUN useradd --system --create-home --home-dir /app urdms
WORKDIR /app
COPY --from=build /src/target/urdms-server.jar /app/urdms-server.jar
USER urdms
EXPOSE 8080
# Heap is capped so the server fits next to PostgreSQL on a 1-2 GB VM. Override with JAVA_OPTS.
ENV JAVA_OPTS="-Xms128m -Xmx384m -XX:+UseSerialGC"
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar /app/urdms-server.jar"]
