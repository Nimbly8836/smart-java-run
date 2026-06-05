# smart-java-run

`smart-java-run` provides the `sjr` command for running Spring Boot jar applications from a project directory. It can detect Maven or Gradle projects, build jars, run in the foreground or as a daemon, stop a managed process, show status, and print the daemon log path.

## Install From This Repo

```sh
bundle install
bundle exec ruby bin/sjr --help
```

For local development, run commands through Bundler:

```sh
bundle exec ruby bin/sjr start
```

## Commands

```sh
sjr init
sjr start [--daemon|--foreground] [--jar PATH] [--profile NAME] [--jrebel] [--watch]
sjr stop [--force]
sjr restart [--jar PATH] [--profile NAME] [--jrebel] [--watch]
sjr status
sjr logs
sjr update
```

`sjr start` searches upward from the current directory for `sjr.toml`, Maven files (`pom.xml`, `mvnw`), or Gradle files (`build.gradle`, `build.gradle.kts`, `gradlew`). If build mode is `auto`, it runs the detected build command before starting:

- Maven wrapper: `./mvnw package -DskipTests`
- Maven: `mvn package -DskipTests`
- Gradle wrapper: `./gradlew bootJar -x test`
- Gradle: `gradle bootJar -x test`

Jar detection prefers `--jar`, then `[app].jar`, then root `target/*.jar`, then root `build/libs/*.jar`, then nested module `**/target/*.jar` and `**/build/libs/*.jar`. Nested detection prefers Maven Spring Boot repackaged jars with a sibling `.jar.original` file. Source, javadoc, plain, and `original-*` jars are ignored.

## Configuration

Run `sjr init` to create `sjr.toml`:

```toml
[app]
name = "app"
build = "auto"
skip_tests = true
# jar = "target/app.jar"

[run]
daemon = true
# profiles = "dev"
java_opts = "-Xmx1g"
app_args = "--server.port=8080"

[env]
# SPRING_PROFILES_ACTIVE = "dev"
# APP_ENV = "local"

[jrebel]
enabled = false
agent_path = ""
# Example native agent path: "/Users/me/Library/Application Support/JetBrains/IntelliJIdea2026.1/plugins/jr-ide-idea/jrebel6/lib/libjrebel64.dylib"

[watch]
enabled = false
command = ""
paths = ["src/main/java", "src/main/resources"]
interval = 1.0
pid_file = ".sjr/watch.pid"
log_file = ".sjr/watch.log"

[paths]
pid_file = ".sjr/app.pid"
log_file = ".sjr/app.log"
```

Run `sjr update` to add newly introduced default keys to an existing `sjr.toml` without overwriting your current values.

`[app].skip_tests` defaults to `true` for fast starts. Set it to `false` to run tests during the automatic Maven or Gradle build. `java_opts` and `app_args` are split with shell-like quoting. `[env]` entries are passed to the Java process in foreground and daemon mode. `--profile` overrides configured profiles and adds `--spring.profiles.active=<profile>` unless the argument is already present; if both `[env].SPRING_PROFILES_ACTIVE` and `[run].profiles` are set, Spring command-line profile arguments normally take precedence.

## JRebel

Enable JRebel with `--jrebel` or `[jrebel].enabled = true`. `agent_path` supports both Java agents and native agents. `.jar` paths are passed as `-javaagent:<path>`, while `.dylib`, `.so`, and `.dll` paths are passed as `-agentpath:<path>`.

For example, either of these is valid:

```toml
[jrebel]
enabled = true
agent_path = "/Users/me/.jrebel/jrebel.jar"
```

```toml
[jrebel]
enabled = true
agent_path = "/Users/me/Library/Application Support/JetBrains/IntelliJIdea2026.1/plugins/jr-ide-idea/jrebel6/lib/libjrebel64.dylib"
```

Agent lookup order is:

1. `[jrebel].agent_path`
2. `JREBEL_JAR`
3. `JREBEL_HOME/jrebel.jar`
4. `~/.jrebel/jrebel.jar`
5. `~/jrebel/jrebel.jar`

## Watch Auto Compile

Use `--watch` or `[watch].enabled = true` with JRebel to compile changed sources automatically. JRebel reloads compiled classes; `sjr` does not reload `.java` files directly.

When `[watch].command` is empty, `sjr` infers a compile command:

- Maven wrapper: `./mvnw compile -DskipTests`
- Maven: `mvn compile -DskipTests`
- Gradle wrapper: `./gradlew classes -x test`
- Gradle: `gradle classes -x test`

Watcher output goes to `.sjr/watch.log` in daemon mode. Stop the watcher with `sjr stop`.

## Daemon Behavior

Daemon mode writes the pid to `.sjr/app.pid` and writes output to `.sjr/app.log`. The log file is replaced on each daemon start or restart, so old startup failures do not mix with the latest run. `sjr stop` only stops a process whose command line includes the expected jar path. `sjr stop --force` sends `KILL` after graceful `TERM` does not stop the process; `sjr restart` uses this forced stop behavior before starting the app again.

## mise

Example `mise.toml` tasks:

```toml
[tasks.start]
run = "bundle exec ruby bin/sjr start"

[tasks.stop]
run = "bundle exec ruby bin/sjr stop"

[tasks.logs]
run = "bundle exec ruby bin/sjr logs"
```
