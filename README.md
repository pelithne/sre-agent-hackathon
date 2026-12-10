# SRE Agent Hackathon Workshop

Master the Azure SRE Agent through hands-on troubleshooting and incident response. This workshop provides a realistic cloud environment where you'll learn to diagnose issues, handle alerts, and implement SRE best practices using Microsoft's intelligent SRE Agent.

## What You'll Learn

- **Incident Detection**: Use SRE Agent to identify and triage application issues
- **Root Cause Analysis**: Leverage AI-powered diagnostics to find problem sources
- **Alert Management**: Configure intelligent alerting and response workflows
- **Automated Remediation**: Implement self-healing systems with SRE Agent automation
- **Performance Investigation**: Analyze application bottlenecks and reliability patterns
- **RCA Documentation**: Generate comprehensive incident reports and learnings

**Supporting Skills:**
- Deploy a realistic multi-tier application as your troubleshooting playground
- Set up comprehensive monitoring and observability with Azure Monitor

## Workshop Environment

The SRE Agent needs a realistic application to troubleshoot. We provide a complete cloud-native stack that serves as your **troubleshooting playground**:

- **REST API**: Python FastAPI service (your primary troubleshooting target)
- **Database**: PostgreSQL with potential connection and performance issues
- **API Gateway**: Azure API Management for security and routing complexity
- **Container Platform**: Azure Container Apps with scaling and resource challenges
- **Monitoring Stack**: Application Insights and Log Analytics for SRE Agent data sources

*The application is intentionally complex enough to generate realistic incidents for SRE Agent practice.*

### Architecture Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                          Internet                               │
└────────────────────────────┬────────────────────────────────────┘
                             │
                             ▼
                  ┌──────────────────────┐
                  │   API Management     │
                  │  (APIM Gateway)      │
                  └──────────┬───────────┘
                             │
                             ▼
                  ┌──────────────────────┐
                  │   Container App      │
                  │   (FastAPI)          │
                  └──────────┬───────────┘
                             │
                             ▼
                  ┌──────────────────────┐
                  │  PostgreSQL          │
                  │  Flexible Server     │
                  └──────────────────────┘

         ┌─────────────────────────────────────┐
         │   Application Insights              │
         │   (Telemetry & Monitoring)          │
         │                                     │
         │   • APIM Request Logs               │
         │   • Container App Traces            │
         │   • Database Dependencies           │
         └─────────────────────────────────────┘
```

## Getting Started

Ready to master the Azure SRE Agent? Follow the workshop exercises in order:

1. **[Part 1: Setup](exercises/part1-setup.md)** - Deploy your troubleshooting environment
2. **[Part 2: Troubleshooting](exercises/part2-troubleshooting.md)** - Learn SRE Agent basics
3. **[Part 3: Incident Response](exercises/part3-incident-response.md)** - Advanced SRE practices
4. TODO: Root Cause Analysis and git integration

Each exercise builds on the previous one and includes hands-on scenarios for practicing real-world SRE Agent skills.

### Repeatable setup

- Start with [Part 1](exercises/part1-setup.md) in Bash. North Europe is the suggested starting region; no region/SKU listing guarantees live capacity.
- Use one password-manager-backed PostgreSQL password across deployment phases; prompts and credential helpers do not print or persist it.
- If another app region is needed, the regional fallback creates non-overlapping networking, bidirectional peering, private DNS links, and app-local monitoring while retaining shared infrastructure. APIM cutover is explicit.
- [Part 3](exercises/part3-incident-response.md) deploys the [CPU/memory alert template](infra/alerts.bicep): CPU >70% and memory >80%, Sev1, per replica. It also documents exact-severity Review-mode SRE response plans and the daily read-only health-check automation.
- [retry.sh](retry.sh) optionally retries a failed empty environment, with explicit cleanup consent. It must not be pointed at the fallback app group.

Setup, updates and tests do not promise Azure capacity. Validate `/health/ready`, actual telemetry ingestion, alert firing and investigation routing before declaring the workshop ready.

### Local validation

Run `python3 -m unittest discover -s tests -v`. Tests use synthetic credentials and mocked Azure/load-generator commands, not live deployments or load. Bicep contract tests require `az bicep` to be installed; build all entry points with:

```bash
for template in infra/*.bicep; do
  az bicep build --file "$template" --stdout > /dev/null || break
done
```
