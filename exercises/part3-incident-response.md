# Part 3: Incident Response

## Overview

In this exercise, you'll learn to set up proactive monitoring and alerting for your Azure infrastructure. You'll configure Azure Monitor alerts and use Azure SRE Agent to investigate incidents and create Root Cause Analysis (RCA) reports (TODO!).

**Estimated Time:** 60-90 minutes

## Prerequisites

- Completed [Part 1: Setup](./part1-setup.md) and [Part 2: Troubleshooting](./part2-troubleshooting.md)
- Working infrastructure with API deployed
- Application Insights configured
- Azure SRE Agent created and configured (from Part 2)

### Load Environment Variables

If you're in a new terminal session, load your workshop environment:

```bash
# Load the workshop environment helper and variables
source scripts/workshop-env.sh
source scripts/get-apim-credentials.sh

# Verify all required variables are set
verify_vars
```

## Learning Objectives

By the end of this exercise, you will:
- Configure Azure Monitor metric alerts using percentage-based metrics
- Create action groups for alert notifications
- Use Azure Container Apps chaos engineering to test alerts
- Configure Azure SRE Agent incident response plans
- Understand Review mode vs. Autonomous mode for agent actions
- Implement automated incident detection and remediation workflows
- Monitor and analyze SRE Agent's automated incident response

---

## Exercise 1: Configure Basic Metric Alerts

### Scenario

Set up alerts to notify you when your application experiences issues before users complain.

### Step 1: Optional Email Action Group

SRE Agent scans Azure Monitor alerts directly; an action group is not required for investigation. Create one only if you also want email notifications, replacing the email placeholder:

```bash
# Create an action group with email notification
az monitor action-group create \
  --name "SRE-Workshop-Alerts" \
  --resource-group $RESOURCE_GROUP \
  --short-name "SREAlert" \
  --action email Admin your-email@example.com
```

### Step 2: Deploy CPU and Memory Alerts

Deploy [alerts.bicep](../infra/alerts.bicep) into the app's resource group. This creates both enabled Sev1 rules idempotently; no app or database credential is needed.

```bash
# Get Container App resource ID and persist it
CONTAINER_APP_ID=$(az containerapp show \
  --name ${BASE_NAME}-dev-api \
  --resource-group "${APPS_RESOURCE_GROUP:-$RESOURCE_GROUP}" \
  --query id -o tsv)

# Save it for future use
set_var CONTAINER_APP_ID "$CONTAINER_APP_ID"

CPU_ALERT_NAME="High-CPU-Container-App-NEU-70"
MEMORY_ALERT_NAME="High-Memory-Container-App-NEU-80"

az deployment group create \
  --name "app-alerts-$(date +%Y%m%d-%H%M%S)" \
  --resource-group "${APPS_RESOURCE_GROUP:-$RESOURCE_GROUP}" \
  --template-file infra/alerts.bicep \
  --parameters baseName="$BASE_NAME" \
  --confirm-with-what-if
```

`CpuPercentage` is a percentage, not `UsageNanoCores`. The rule fires when any replica's one-minute average is strictly greater than 70%, and evaluates every minute. Azure Monitor severity `1` is **Sev1 / Error**, used here for high severity; `0` is Critical and `2` is Warning.

For email notifications, rerun the deployment with `--parameters actionGroupIds='["<full-action-group-resource-id>"]'`. Include that parameter on later deployments to retain notifications. The stable alert titles retain `NEU` for compatibility with the response plans from this workshop; the actual scope is always the app in the deployment resource group. If you override the title parameters, update the response plans to match.

Creating enabled alert rules alone does not create incidents or prove the response plans work. These percentage metrics are currently Preview and must be supported by Container Apps in your target region; deployment errors must not be bypassed with metric validation disabled.

### Step 3: Confirm Memory Alert Settings

The same template creates `High-Memory-Container-App-NEU-80`, evaluating each replica's average `MemoryPercentage > 80` over one minute, every minute.

The memory rule uses **Sev1 / Error**, matching the CPU rule. The CPU response plan's title filter does not match this rule. To investigate memory alerts automatically, create a separate response plan with **Title contains** `High-Memory-Container-App-NEU-80`, **Severity** Sev1 only, and **Review** mode, following Exercise 2.

### Step 6: Verify Alerts

```bash
# List all alerts
az monitor metrics alert list \
  --resource-group "${APPS_RESOURCE_GROUP:-$RESOURCE_GROUP}" \
  --output table

# Get detailed alert configuration
az monitor metrics alert show \
  --name "$CPU_ALERT_NAME" \
  --resource-group "${APPS_RESOURCE_GROUP:-$RESOURCE_GROUP}" \
  --query '{name:name,enabled:enabled,severity:severity,window:windowSize,evaluation:evaluationFrequency,criteria:criteria}'
```

### Step 7: Test CPU Alert by Generating CPU Load

Now you'll trigger the CPU alert by using the Chaos Dashboard to simulate high CPU usage.

**Enable CPU Spike:**

1. Open the Chaos Dashboard in your browser (from Part 2, Step 4)
2. Find the ** CPU Spike** fault card
3. Set the intensity slider to **90** (this will cause the container to use ~90 CPU)
4. Click **Enable** to activate the CPU spike

**Monitor the Alert:**

Wait 3-5 minutes for the alert to trigger. 

The alert will fire when a replica's average CPU usage exceeds 70% over a 1-minute window. The alert is evaluated every minute. Allow several minutes for metric ingestion and evaluation; trigger timing is not guaranteed.

**Expected Result:** The alert appears as **Fired**, with severity **Sev1**, in Azure Monitor. Email is sent only if the notification action group is attached to this rule.

### Step 8: Clear Alert by Stopping CPU Load

Once you've verified the alert fired, disable the chaos fault to clear the alert.

**Disable CPU Spike:**

1. In the Chaos Dashboard, find the **CPU Spike** card
2. Click **Disable** to stop the CPU spike

**Check Alert Status:**

```bash
# View alert history
az monitor metrics alert show \
  --name "$CPU_ALERT_NAME" \
  --resource-group "${APPS_RESOURCE_GROUP:-$RESOURCE_GROUP}" \
  --query "{name:name, enabled:enabled, description:description, condition:criteria}" \
  --output json | jq
```

### Step 8: Test Memory Alert by using up RAM

Now you'll trigger the Memory alert by using the Chaos Dashboard to simulate a memory leak.

**Enable Memory Leak:**

1. Open the Chaos Dashboard in your browser (from Part 2, Step 4)
2. Find the **Memory Leak** fault card
3. Set the time  slider to **1** (to quickly use up all the RAM)
4. Click **Enable** to activate the Memory Leak

**Monitor the Alert:**

Wait 2-4 minutes for the alert to trigger. 

The alert will fire when a replica's average memory utilization exceeds 80% over a 1-minute window. The alert is evaluated every minute. Allow several minutes for metric ingestion and evaluation; trigger timing is not guaranteed.

**Expected Result:** The alert appears as **Fired**, with severity **Sev1**, in Azure Monitor. Email is sent only if the notification action group is attached to this rule.

### Step 8: Clear Alert by Stopping Memory Leak

Once you've verified the alert fired, disable the chaos fault to clear the alert.

**Disable Memory Leak:**

1. In the Chaos Dashboard, find the **Memory Leak** card
2. Click **Disable** to stop the memory leak

**Check Alert Status:**

```bash
# View alert history
az monitor metrics alert show \
  --name "$MEMORY_ALERT_NAME" \
  --resource-group "${APPS_RESOURCE_GROUP:-$RESOURCE_GROUP}" \
  --query "{name:name, enabled:enabled, description:description, condition:criteria}" \
  --output json | jq
```

---

## Exercise 2: Create an Incident Response Plan

### Scenario

In Exercise 1, you created alerts that send email notifications. However, in production SRE environments, you need automated incident response workflows that can diagnose issues, suggest remediation, and even take corrective actions. In this exercise, you'll configure an **Incident Response Plan** in Azure SRE Agent that automatically handles incidents triggered by your High-CPU alert.

### What is an Incident Response Plan?

An incident response plan in Azure SRE Agent defines:
- **Which incidents** should be handled (filters)
- **How autonomous** the agent should be (review vs. autonomous mode)
- **Custom instructions** for how the agent should diagnose and resolve issues
- **What tools** the agent can use during incident response

When an Azure Monitor alert fires, the SRE Agent can automatically:
1. Detect the incident and create a new investigation thread
2. Gather diagnostic data from affected resources
3. Perform root cause analysis
4. Suggest remediation steps
5. Execute fixes (if configured in autonomous mode)

### Step 1: Access Incident Management Settings

Navigate to the SRE Agent incident management configuration.

Use the Azure SRE Agent portal to select an exact Azure Monitor severity. Do not substitute a generic "high" priority preset: it can represent multiple incident priorities rather than exactly Sev1.

**In the Azure Portal:**

1. Search for and select **Azure SRE Agent**
2. Select your agent (created in Part 2, should be in resource group `${BASE_NAME}-sre-agent-rg`)
3. Go to **Incidents** > **Triggers & response plans** (called **Incident management** in older portal versions).
4. Verify **Azure Monitor connected**. If needed, choose **Connect an incident platform**, select **Azure Monitor**, and include the subscription containing the CPU alert.
5. Verify the agent's managed identity has monitoring access to the subscription, and access to both the original infrastructure and regional application resource groups for investigation.


### Step 2: Review Existing Incident Response Plans

Inspect existing plans before creating a new one. Do not assume a default plan exists or that its filters and autonomy settings are appropriate.

Check for a quickstart or catch-all plan that could also match this CPU alert. Review and, when appropriate, disable that overlapping plan to avoid duplicate investigations or an unintended autonomous response. Do not delete unrelated plans.

### Step 3: Create a Custom Response Plan for High-CPU Incidents

Create a specialized incident response plan specifically for CPU-related issues.

**In the Azure Portal:**

1. In **Incidents** > **Triggers & response plans**, select **Create a response plan**
2. Configure the plan with the following settings:

**Plan Details:**
- **Incident response plan name**: `High-CPU-NEU-Sev1-Investigation`

**Choose filter parameters** (Step 1 of wizard):
- **Severity**: **Sev1 / Error only**. Deselect every other severity.
- **Title contains**: `High-CPU-Container-App-NEU-70` (the complete alert rule name).
- **Title does not contain**: Leave empty unless an exclusion is required.
- **Response subagent**: Select the available general investigation agent, or an existing Container Apps investigator with access to the application's resources and telemetry.

**Agent autonomy level**
- Explicitly select **Review**. Do not assume this is the default: some versions default to Autonomous.
- Enable the response plan (status **On**).

The title and severity criteria must both match: **title contains the rule name AND severity equals Sev1**. Title matching is against the alert title/rule name, not merely its description. A Sev2 alert with the same title, or a Sev1 alert with an unrelated title, must not start this plan.

Use the following investigation guide in the selected response subagent's instructions or the plan's custom instructions, if available:

> Investigate the fired High-CPU-Container-App-NEU-70 alert on the North Europe Container App. Confirm the affected replica, CPU percentage and allocation, request traffic, scaling behavior, recent revisions/deployments, and application/system logs in the app-local North Europe Log Analytics workspace and Application Insights component. Check for an intentionally enabled CPU chaos fault, but do not assume it is the cause. Correlate with the shared APIM and private PostgreSQL dependencies when needed. Report evidence, likely root cause, and recommended next steps. Require approval before changing resources, scaling, restarting, changing credentials, or disabling a fault.

Select **Next** to preview matching incidents, then **Create**. An empty preview before the rule has fired is expected; it is not proof that the plan matches. Verify the saved plan shows **On**, **Review**, the exact title filter, and only **Sev1**. See [Microsoft's incident response tutorial](https://learn.microsoft.com/azure/sre-agent/automate-incidents).

Create the memory response plan separately:

| Setting | CPU plan | Memory plan |
| --- | --- | --- |
| Name | `High-CPU-NEU-Sev1-Investigation` | `High-Memory-NEU-Sev1-Investigation` |
| Title contains | `High-CPU-Container-App-NEU-70` | `High-Memory-Container-App-NEU-80` |
| Severity | Sev1 only | Sev1 only |
| Mode / status | Review / On | Review / On |

For the memory investigation, examine working set versus allocated memory, replica restarts/OOM events, scaling, recent changes and the memory-leak chaos fault. Require approval before remediation. These portal steps are intentionally explicit: the available generic "high" API preset can include multiple priorities and is not an exact Sev1 filter.

### Step 7: Trigger a Real Incident

Generate a real high-CPU incident to see your response plan in action:

**Enable CPU Spike:**

1. Open the Chaos Dashboard
2. Find the **CPU Spike** fault
3. Set intensity to **90%**
4. Click **Enable**

**Wait for the alert to fire** (3-5 minutes based on your alert configuration)

### Step 8: Monitor SRE Agent's Automated Response

Once the alert fires, Azure SRE Agent will automatically process the incident:

**In the Azure Portal:**

1. Go to your SRE Agent
2. Select the **Chat** tab
3. Look for a new conversation thread created automatically

The agent should:
- Display the incident details (Alert: High-CPU-Container-App-NEU-70, severity: Sev1)
- Show its diagnostic analysis
- Provide CPU metrics and trends
- Identify the chaos fault as the root cause
- Suggest disabling the CPU Spike fault as remediation

Verify the Azure Monitor alert instance is **Fired**, the SRE Agent incident identifies the intended response plan, and a new investigation thread is actually created. Creating a rule/plan or testing an action-group notification is not an end-to-end trigger test. The Azure Monitor scanner normally checks every minute, but ingestion and investigation may take longer. If no investigation starts, check the exact title/severity filters, plan status, overlapping plans, Azure Monitor connection, and managed-identity permissions before generating more load.

**Review the agent's analysis:**

The agent will present its findings and wait for your approval (since you're in Review mode). Review the proposed actions before approving.

### Step 9: Approve Remediation (Optional)

If you want the agent to take action:

1. Review the agent's recommended remediation steps
2. If you approve, click **Approve** or respond with "yes, please proceed"
3. The agent will execute the approved actions (e.g., suggest disabling the chaos fault)

**Alternatively, manually remediate:**

Go to the Chaos Dashboard and click **Disable** on the CPU Spike fault.

### Step 10: Review Incident Summary

After the incident is resolved, the agent provides a summary:

**In the Incident Management dashboard:**

1. Select the **Incident management** tab
2. Review the incident metrics:
   - Incidents reviewed by agent
   - Incidents mitigated
   - Incidents requiring human action

**Check the incident thread:**

In the chat interface, review:
- Complete diagnostic timeline
- Root cause analysis
- Actions taken or recommended
- Incident resolution confirmation

### Key Learnings

- **Incident Response Plans** automate the detection and handling of specific incident types
- **Filters** ensure the right plan handles the right incidents
- **Custom instructions** guide the agent's diagnostic and remediation approach
- **Review mode** provides safety by requiring human approval for actions
- **Autonomous mode** enables full automation for well-understood incident patterns
- **Testing** allows you to validate response plans before deploying to production

## Exercise 3: Schedule a Daily Health Check

In the SRE Agent's **Automation** area, create a scheduled task. Choose a daily execution time and explicitly verify the displayed time zone. Use **Daily Application Health Check** as the title (append the application region if desired). Replace the placeholders below with your actual base name and resource groups before saving the task details:

> Perform a daily, read-only health check of `<base-name>-dev-api` in `<app-resource-group>`. Include its Container Apps environment, app-local Log Analytics and Application Insights, plus shared APIM and private PostgreSQL in `<infrastructure-resource-group>`.
>
> Check environment provisioning, active revisions, replica availability, restarts and scaling failures. Test `/health` and `/health/ready` with bounded timeouts. Verify authenticated APIM routing without printing credentials.
>
> Review the last 24 hours of per-replica CPU and memory. Highlight one-minute CPU averages above 70% or memory averages above 80%. Review active and resolved alerts, prioritizing Sev0 and Sev1. Inspect console/system logs and Application Insights for recurring exceptions, HTTP 5xx, latency and database failures. Verify fresh telemetry reaches the app-local workspace. Check private networking, DNS, PostgreSQL state and recent deployments/configuration changes.
>
> Report Healthy, Degraded, Unhealthy or Unknown, the UTC reporting window, component status, evidence with timestamps/resource links, and recommended next actions. Distinguish missing permissions/data and low traffic from confirmed failures; never mark an unsupported check healthy.
>
> Do not restart, scale, deploy, start stopped resources, change credentials, enable chaos faults or modify resources. Report stopped resources and request approval for remediation.

Select Review mode where offered. Preview/run the read-only task once and verify it can access both resource groups and the correct monitoring workspace. Save the daily schedule only after reviewing the report. An enabled schedule is not evidence that checks succeeded; verify its next run and report, including reporting gaps.

### Best Practices for Production

1. **Start with Review Mode**: Gain confidence in agent recommendations before enabling autonomous actions
2. **Create Specialized Plans**: Different plans for different incident types (CPU, memory, errors, etc.)
3. **Include Runbook Knowledge**: Add your team's tribal knowledge to custom instructions
4. **Test Regularly**: Use historical incidents to validate and refine response plans
5. **Monitor Agent Actions**: Review incident dashboard regularly to identify improvement opportunities
6. **Iterate**: Update custom instructions based on incident outcomes and team feedback

---
