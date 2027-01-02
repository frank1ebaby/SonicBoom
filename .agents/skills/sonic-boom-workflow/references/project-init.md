Create `project.md` at the project root using [the project template](project-template.md). Leave the template unchanged.

## Execution Steps

### Step 1: Comprehensive Project Scan

Systematically scan the project across the following dimensions:

1. **Root-level files**: Read `package.json`, `pyproject.toml`, `go.mod`, `Cargo.toml`, `Makefile`, `README.md`, and similar config files to identify the tech stack, dependencies, and scripts
2. **Directory structure**: Understand module organization and file layout
3. **Entry files**: Locate `main` / `index` / `app` entry points and understand how the project starts
4. **Core modules**: Identify directories and key files where business logic is concentrated
5. **Configuration files**: Examine environment variables, database configs, API configs, etc.
6. **Test directory**: Assess test coverage

### Step 2: Synthesis

Extract the following from your scan:

- **One-liner**: What is this project?
- **Tech stack**: Languages, frameworks, databases, middleware, deployment method
- **Core features**: 3–8 major functional modules, each described in one sentence
- **Architecture**: Monolith / microservices / front-end & back-end split / event-driven, etc.
- **Key commands**: How to run, build, and test

### Step 3: Write project.md

Replace the placeholders with verified project details.

#### Project Overview
- Background: why this project exists, what problem it solves
- Target users: who uses it
- Core value: the key benefit it delivers

#### Core Requirements
- Infer from code where possible: performance targets, security measures, compatibility requirements, etc.
- If not inferrable from code, write "TBD" and explain why

#### Project Structure
- Present a simplified directory tree (2–3 levels deep) in a code block
- Add a one-line comment for each key directory explaining its purpose

#### Core Features
- One line per feature, format: `- **Feature Name**: one-sentence description`

#### Change Log
- Keep the table structure; mark the first row as "Initialized project document"

## Output Format

Create `project.md` in the project root directory, then output the final content for confirmation.

## Notes

- Do not guess uncertain information — mark it as "TBD"
- Wrap the project structure in a code block
- Preserve the template's Markdown format and section structure
