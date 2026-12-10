targetScope = 'resourceGroup'

@description('Base name matching the deployed Container App')
@minLength(3)
@maxLength(15)
param baseName string

@description('Environment name matching the deployed Container App')
param environmentName string = 'dev'

@description('Existing action group resource IDs for optional notifications')
param actionGroupIds array = []

@description('Stable CPU alert title used by the SRE response plan')
param cpuAlertName string = 'High-CPU-Container-App-NEU-70'

@description('Stable memory alert title used by the SRE response plan')
param memoryAlertName string = 'High-Memory-Container-App-NEU-80'

resource app 'Microsoft.App/containerApps@2024-03-01' existing = {
  name: '${baseName}-${environmentName}-api'
}

var rules = [
  {
    name: cpuAlertName
    metric: 'CpuPercentage'
    threshold: 70
  }
  {
    name: memoryAlertName
    metric: 'MemoryPercentage'
    threshold: 80
  }
]

resource alerts 'Microsoft.Insights/metricAlerts@2018-03-01' = [for rule in rules: {
  name: rule.name
  location: 'global'
  properties: {
    description: '${app.name}: average replica ${rule.metric} exceeds ${rule.threshold}% over one minute. Investigation only; remediation requires approval.'
    enabled: true
    severity: 1
    scopes: [
      app.id
    ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT1M'
    autoMitigate: true
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'cond0'
          criterionType: 'StaticThresholdCriterion'
          metricNamespace: 'Microsoft.App/containerApps'
          metricName: rule.metric
          operator: 'GreaterThan'
          threshold: rule.threshold
          timeAggregation: 'Average'
          dimensions: [
            {
              name: 'podName'
              operator: 'Include'
              values: [
                '*'
              ]
            }
          ]
        }
      ]
    }
    actions: [for actionGroupId in actionGroupIds: {
      actionGroupId: actionGroupId
    }]
  }
}]

@description('Title filter for the CPU incident response plan')
output cpuAlertTitle string = cpuAlertName

@description('Title filter for the memory incident response plan')
output memoryAlertTitle string = memoryAlertName
