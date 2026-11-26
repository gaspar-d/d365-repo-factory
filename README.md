# d365-repo-factory (demo)

Self-service creation of Dynamics 365 PCF repositories from a GitHub Issue Form.

**Use:** Issues → New issue → "New repository: Dynamics 365 PCF control" → fill → Submit.
The workflow `.github/workflows/create-pcf-repo.yml` then:

1. parses the form (`.github/scripts/parse-issue.js`);
2. runs the PCF Implementation Kit (`pcf-kit/new-pcf-project.sh`) to generate the control + Solution;
3. creates the repo from the template `template-pcf-d365` (CI, Dependabot, PR template, CODEOWNERS);
4. pushes the generated project, adds topics;
5. records new publishers in `pcf-kit/publishers.json`;
6. comments the link on the issue and closes it (or comments the error).

**Setup:** secret `REPO_FACTORY_TOKEN` (PAT that can create repositories for the owner).
