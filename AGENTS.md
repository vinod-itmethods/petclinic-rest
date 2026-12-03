# AGENTS.md

This file tells coding agents how to build, test and change this repository.
Read it before you change code.

## What this repository is

This is the REST backend of the Spring PetClinic sample application.
It has no user interface. It serves a JSON API for owners, pets, visits, vets, specialties and users.
This copy is the target repository of a Reign Factory demo. SonarQube Cloud analyzes each pull request.

| Item | Value |
|---|---|
| Language and build | Java 17, Maven wrapper (`./mvnw`), Spring Boot |
| Default branch | `master` |
| API address when it runs | `http://localhost:9966/petclinic/` |
| API contract | `src/main/resources/openapi.yml` |
| Default database | H2 in memory, profile `h2,spring-data-jpa` |

## Commands

Run each command from the repository root.

| Task | Command |
|---|---|
| Build, run all tests, write the coverage report | `./mvnw -B verify` |
| Run one test class | `./mvnw -B test -Dtest=OwnerRestControllerV1Tests` |
| Start the application | `./mvnw spring-boot:run` |

`./mvnw -B verify` takes about two minutes. It must pass before you push.

## Layout

All application code is below `src/main/java/org/springframework/samples/petclinic/`.

| Package | Contents |
|---|---|
| `rest/controller` | REST controllers. They implement the interfaces that the build generates from `openapi.yml`. |
| `rest/advice`, `rest/validation` | Error mapping and request validation. |
| `mapper` | MapStruct mappers between entities and DTOs. |
| `service` | `ClinicService` and `UserService`. Controllers call services, not repositories. |
| `repository` | Repository interfaces, with three implementations: `jdbc`, `jpa`, `springdatajpa`. |
| `model` | JPA entities. |
| `security` | Roles and the basic authentication configuration. |

The build generates the API interfaces (`rest.api`) and the DTOs (`rest.dto`) from `openapi.yml`.
Do not write these classes by hand. Change `openapi.yml`, then build.

## Rules for a change

1. Keep one change to one issue. Do not refactor code outside the issue.
2. When you change the API, change `openapi.yml` first.
3. When you change a repository interface, change all three implementations: `jdbc`, `jpa` and `springdatajpa`.
4. Add or adjust tests when behavior changes. Do not weaken an assertion to make a test pass.
5. Do not add a dependency unless the issue asks for it.
6. Do not change files in `.github/` unless the issue asks for it.

## Quality gate

Each pull request must pass the SonarQube Cloud gate "Sonar way for Agentic AI". The gate applies to new code:

- no new bug, vulnerability or dependency risk of high severity
- coverage of new code of 80% or more
- duplication of new code of 3% or less

Before you push:

1. Run `./mvnw -B verify`.
2. If the `sonar` command is available, analyze your change with it and fix each finding in code that you changed.
3. Do not push a secret. Do not disable a rule or a test to pass the gate.
