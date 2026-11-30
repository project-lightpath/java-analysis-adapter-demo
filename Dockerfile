# Lightpath adapter demo image: the real Lightwell application, analyzed
# in one container.
#
# Prerequisite: ./run-demo.sh has been run once (it materializes the
# adapter/ and app/ checkouts this build copies).
#
#   podman build -t adapter-demo .   # or: docker build -t adapter-demo .
#   podman run --rm adapter-demo     # or: docker run --rm adapter-demo
#
# The run prints the reachability answer (per attested symbol, per-edge
# certainty) to stdout. Mount a volume on /out to keep the artifacts.

# ---- Build stage: the adapter classes and the application build ----
FROM maven:3.9-eclipse-temurin-17 AS build
WORKDIR /work

# The adapter: compile and gather its runtime dependencies.
COPY adapter/pom.xml ./adapter/
COPY adapter/src ./adapter/src
COPY adapter/spike ./adapter/spike
RUN mvn -B -ntp -q -f adapter/pom.xml package -DskipTests \
 && mvn -B -ntp -q -f adapter/pom.xml dependency:copy-dependencies \
      -DoutputDirectory=/work/adapter/target/libs -DincludeScope=runtime

# The Lightwell application: compile and stage its dependency jars.
COPY app/apps/spring-boot-example/application/pom.xml ./app/application/
COPY app/apps/spring-boot-example/application/src ./app/application/src
RUN mvn -B -ntp -q -f app/application/pom.xml package -DskipTests \
 && mvn -B -ntp -q -f app/application/pom.xml dependency:copy-dependencies \
      -DoutputDirectory=/work/app/application/target/libs -DincludeScope=runtime \
 && ls /work/app/application/target/libs/*.jar | paste -sd: - > /work/app-classpath.txt

# ---- Runtime stage ----
# A JDK (not JRE) is required: the adapter's javac symbol index loads
# jdk.compiler's com.sun.source.* APIs at analysis time.
FROM eclipse-temurin:17-jdk
WORKDIR /work
# python3: the entrypoint renders the context and prints the summary.
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends python3 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /work/adapter/target/classes ./adapter-classes
COPY --from=build /work/adapter/target/libs ./libs
COPY --from=build /work/app/application/target/classes ./app/application/target/classes
COPY --from=build /work/app/application/target/libs ./app/application/target/libs
# The adapter scans SOURCE (the javac symbol index): the application's
# sources ride in the runtime image alongside its compiled classes.
COPY app/apps/spring-boot-example/application/src ./app/application/src
COPY --from=build /work/app-classpath.txt ./
COPY context.template.json attestation-manifest.json run-in-container.sh ./
RUN chmod +x run-in-container.sh && mkdir -p /out
ENTRYPOINT ["./run-in-container.sh"]
