# Security policy

headwater holds application data for one user or tenant at a time, in memory and, if
you choose so, on disk. Its servers hold the data of many. We treat these as
vulnerabilities:

- data loaded for one scope becoming visible in another
- keys, scopes, values or original error text appearing in diagnostic events or
  in the text form of a headwater type
- a device that reads or changes records on a server that its user may not

## Supported versions

Only the latest release is supported.

## Reporting a vulnerability

Please **do not open a public issue**. Use GitHub's
[private vulnerability reporting](https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability)
on this repository ("Security" tab, then "Report a vulnerability").

Include the version, your Dart or Flutter version, and a small reproduction with
made-up data. We aim to reply within 7 days.
