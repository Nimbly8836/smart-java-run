# JRebel watch/monitoring research

- **Question:** What does official JRebel watch, and is `smart-java-run`'s watch conceptually wrong?
- **Scope:** Official JRebel documentation/support pages and official Maven/Gradle documentation only.
- **Research date:** 2026-09-03

## Short answer

`smart-java-run`'s watch is not conceptually wrong if it is understood as a **source-file watcher that triggers compilation**. JRebel is a separate runtime layer: it monitors compiled classes/resources in runtime classpath locations and reloads them into an already-running JVM. The correct pipeline is:

```text
source edit -> sjr watcher notices it -> Maven/Gradle compiles -> monitored .class/resource changes -> JRebel reloads
```

It would be conceptually wrong to say that JRebel watches `src/main/java`, that JRebel compiles `.java` files, or that a successful sjr compile alone guarantees a runtime reload.

## What JRebel monitors

The official JRebel FAQ states:

- JRebel “monitors the folders from which classes are loaded and those which are specified in the `rebel.xml` configuration file.”
- For a loaded class, it finds a corresponding `.class` file from the classpath (including `WEB-INF/classes`) or locations in `rebel.xml`; it then monitors that `.class` file's timestamp for changes.
- JRebel can monitor `.class` files in JARs when those JARs are specified in `rebel.xml`.
- JRebel uses OS file-change notification where available, and otherwise checks each file's last-modified timestamp.
- JRebel also uses framework-specific plugins for configuration changes such as annotations, XML, and property files.

Source: [JRebel FAQ](https://www.jrebel.com/jrebel/learn/faq) (FAQ answers “Are the classes monitored?”, “How does JRebel work?”, and resource reloading).

`rebel.xml` defines the locations. JRebel's reference says packaged WAR/JAR/EAR deployments use `rebel.xml`; its `<classpath>` can contain `dir`, `dirset`, `jar`, and `jarset`, and `<dir>` names a filesystem directory with optional include/exclude patterns. The reference explicitly says the configured directories and archives are monitored. `<web>`/`<link>` maps web/static resources to workspace directories.

Sources: [Application configuration using rebel.xml](https://manuals.jrebel.com/jrebel/standalone/config.html), [rebel.xml reference](https://manuals.jrebel.com/jrebel/standalone/advanced-config.html).

**Therefore, JRebel does not have a general source-tree watch list.** A source directory is relevant only if it is also a runtime class/resource location mapped by the classpath or `rebel.xml`; ordinary `.java` files are not the reload input.

## What triggers reload, and what does not

1. A changed file must be in a JRebel-monitored runtime location.
2. Java source must first be compiled into the monitored `.class` location. JRebel's support guide specifically tells users to verify that classes are recompiled and that the monitored folder is the IDE/build output folder.
3. JRebel reloads a class after detecting the changed compiled class. The support guide cautions that merely changing a class does not produce a reload observation unless a previous version was already loaded/accessed.
4. The application must execute/access the changed code for the behavioral change to be observable. Reloading does not rerun constructors or initializers for existing objects.
5. Resource/configuration behavior may additionally depend on the relevant JRebel framework plugin.

Sources: [Classes or resources are not reloaded](https://manuals.jrebel.com/jrebel/misc/firstaid.html), [JRebel custom plugins: monitoring class changes](https://manuals.jrebel.com/jrebel/advanced/custom.html).

JRebel is attached to the JVM; the official Spring Boot page shows `java -agentpath:[path/to/JRebel library] -jar myapp-boot.jar` and says Spring Boot also needs `rebel.xml` to map the workspace to the deployed application: [JRebel with Spring Boot](https://manuals.jrebel.com/jrebel/standalone/springboot.html).

## Comparison with this repository

- [`lib/sjr/watcher.rb`](../../lib/sjr/watcher.rb) recursively snapshots the configured `watch.paths`, compares file mtimes/existence, applies polling plus debounce, and runs a configured command. It excludes path segments `target`, `build`, and `.sjr`.
- [`lib/sjr/detectors.rb`](../../lib/sjr/detectors.rb) infers `mvn[w] compile -DskipTests` or `gradle[w] classes -x test`. Maven documents `compile` as the phase that compiles project source; Gradle documents `classes` as preparing a source set's compiled classes and resources. Sources: [Maven lifecycle](https://maven.apache.org/guides/introduction/introduction-to-the-lifecycle.html), [Gradle Java Plugin](https://docs.gradle.org/current/userguide/java_plugin.html).
- [`lib/sjr/command_builder.rb`](../../lib/sjr/command_builder.rb) adds the configured JRebel agent to the separate Java application command (`-javaagent` for `.jar`, `-agentpath` for native libraries). The agent is not part of the watcher process.

## Verdict and operational implication

The design is sound as a two-process/two-layer arrangement: sjr detects **source** changes and asks the build tool to produce **runtime artifacts**; the JRebel agent detects changes in its own mapped runtime locations and reloads them.

The important failure mode is a mapping mismatch. `src/main/java` and `src/main/resources` may be correct sjr inputs, but they are not, by themselves, proof that JRebel monitors `target/classes`, `build/classes/...`, or resources inside the launched executable JAR. For packaged Spring Boot execution, users must have a recognized `rebel.xml`/classpath mapping (and the corresponding output must actually be updated). The documentation and status model should distinguish **watch detected**, **compile succeeded**, and **JRebel reload observed** rather than treating them as one event.
