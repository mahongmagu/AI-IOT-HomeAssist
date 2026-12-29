// 场景自动化API服务
import http from '@ohos.net.http';
import hilog from '@ohos.hilog';
import { ServerConfig } from '../model/ServerConfig';
import { ApiService } from './ApiService';
import {
  SceneRequest,
  SceneListResponse,
  SceneApiResponse,
  SceneBaseResponse,
  SceneTriggerResponse,
  TriggerLogResponse
} from '../model/SceneModel';

const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'SceneService';

export class SceneService {
  private static instance: SceneService;

  private constructor() {}

  static getInstance(): SceneService {
    if (!SceneService.instance) {
      SceneService.instance = new SceneService();
    }
    return SceneService.instance;
  }

  // 获取所有场景
  async getAllScenes(): Promise<SceneListResponse> {
    const url: string = `${ServerConfig.getApiBaseUrl()}/api/scenes`;

    try {
      const response = await ApiService.getInstance().authedRequest(url, {
        method: http.RequestMethod.GET,
        header: {
          'Content-Type': 'application/json'
        },
        connectTimeout: 10000,
        readTimeout: 10000
      });

      if (response.responseCode === 200) {
        const result = JSON.parse(response.result as string) as SceneListResponse;
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Get scenes success: %{public}d', [result.code]);
        return result;
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Get scenes failed: %{public}d', [response.responseCode]);
      return {
        code: response.responseCode,
        msg: `请求失败: ${response.responseCode}`
      };
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Get scenes error: %{public}s', [(error as Error).message]);
      return {
        code: 500,
        msg: (error as Error).message
      };
    }
  }

  // 创建场景
  async createScene(scene: SceneRequest): Promise<SceneApiResponse> {
    const url: string = `${ServerConfig.getApiBaseUrl()}/api/scenes`;

    try {
      const response = await ApiService.getInstance().authedRequest(url, {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/json'
        },
        extraData: JSON.stringify(scene),
        connectTimeout: 10000,
        readTimeout: 10000
      });

      if (response.responseCode === 200) {
        const result = JSON.parse(response.result as string) as SceneApiResponse;
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Create scene success: %{public}d', [result.code]);
        return result;
      }
      const errorResult: string = response.result as string;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Create scene failed: %{public}d, response: %{public}s',
        [response.responseCode, errorResult]);
      return {
        code: response.responseCode,
        msg: errorResult || `请求失败: ${response.responseCode}`
      };
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Create scene error: %{public}s', [(error as Error).message]);
      return {
        code: 500,
        msg: (error as Error).message
      };
    }
  }

  // 更新场景
  async updateScene(sceneId: string, scene: SceneRequest): Promise<SceneApiResponse> {
    const url: string = `${ServerConfig.getApiBaseUrl()}/api/scenes/${sceneId}`;

    try {
      const response = await ApiService.getInstance().authedRequest(url, {
        method: http.RequestMethod.PUT,
        header: {
          'Content-Type': 'application/json'
        },
        extraData: JSON.stringify(scene),
        connectTimeout: 10000,
        readTimeout: 10000
      });

      if (response.responseCode === 200) {
        const result = JSON.parse(response.result as string) as SceneApiResponse;
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Update scene success: %{public}d', [result.code]);
        return result;
      }
      const errorResult: string = response.result as string;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Update scene failed: %{public}d, response: %{public}s',
        [response.responseCode, errorResult]);
      return {
        code: response.responseCode,
        msg: errorResult || `请求失败: ${response.responseCode}`
      };
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Update scene error: %{public}s', [(error as Error).message]);
      return {
        code: 500,
        msg: (error as Error).message
      };
    }
  }

  // 删除场景
  async deleteScene(sceneId: string): Promise<SceneBaseResponse> {
    const url: string = `${ServerConfig.getApiBaseUrl()}/api/scenes/${sceneId}`;

    try {
      const response = await ApiService.getInstance().authedRequest(url, {
        method: http.RequestMethod.DELETE,
        header: {
          'Content-Type': 'application/json'
        },
        connectTimeout: 10000,
        readTimeout: 10000
      });

      if (response.responseCode === 200) {
        const result = JSON.parse(response.result as string) as SceneBaseResponse;
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Delete scene success: %{public}d', [result.code]);
        return result;
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Delete scene failed: %{public}d', [response.responseCode]);
      return {
        code: response.responseCode,
        msg: `请求失败: ${response.responseCode}`
      };
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Delete scene error: %{public}s', [(error as Error).message]);
      return {
        code: 500,
        msg: (error as Error).message
      };
    }
  }

  // 手动触发场景（不检查条件，直接执行所有动作）
  async triggerScene(sceneId: string): Promise<SceneTriggerResponse> {
    const url: string = `${ServerConfig.getApiBaseUrl()}/api/scenes/${sceneId}/trigger`;

    try {
      const response = await ApiService.getInstance().authedRequest(url, {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/json'
        },
        connectTimeout: 10000,
        readTimeout: 10000
      });

      if (response.responseCode === 200) {
        const result = JSON.parse(response.result as string) as SceneTriggerResponse;
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Trigger scene success: %{public}d', [result.code]);
        return result;
      }
      const errorResult: string = response.result as string;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Trigger scene failed: %{public}d, response: %{public}s',
        [response.responseCode, errorResult]);
      return {
        code: response.responseCode,
        msg: errorResult || `请求失败: ${response.responseCode}`
      };
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Trigger scene error: %{public}s', [(error as Error).message]);
      return {
        code: 500,
        msg: (error as Error).message
      };
    }
  }

  // 获取触发日志
  async getTriggerLog(limit: number = 50): Promise<TriggerLogResponse> {
    const url: string = `${ServerConfig.getApiBaseUrl()}/api/scenes/trigger-log?limit=${limit}`;

    try {
      const response = await ApiService.getInstance().authedRequest(url, {
        method: http.RequestMethod.GET,
        header: {
          'Content-Type': 'application/json'
        },
        connectTimeout: 10000,
        readTimeout: 10000
      });

      if (response.responseCode === 200) {
        const result = JSON.parse(response.result as string) as TriggerLogResponse;
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Get trigger log success: %{public}d', [result.code]);
        return result;
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Get trigger log failed: %{public}d', [response.responseCode]);
      return {
        code: response.responseCode,
        msg: `请求失败: ${response.responseCode}`
      };
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Get trigger log error: %{public}s', [(error as Error).message]);
      return {
        code: 500,
        msg: (error as Error).message
      };
    }
  }

  // 清空触发日志
  async clearTriggerLog(): Promise<SceneBaseResponse> {
    const url: string = `${ServerConfig.getApiBaseUrl()}/api/scenes/trigger-log`;

    try {
      const response = await ApiService.getInstance().authedRequest(url, {
        method: http.RequestMethod.DELETE,
        header: {
          'Content-Type': 'application/json'
        },
        connectTimeout: 10000,
        readTimeout: 10000
      });

      if (response.responseCode === 200) {
        const result = JSON.parse(response.result as string) as SceneBaseResponse;
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Clear trigger log success: %{public}d', [result.code]);
        return result;
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Clear trigger log failed: %{public}d', [response.responseCode]);
      return {
        code: response.responseCode,
        msg: `请求失败: ${response.responseCode}`
      };
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Clear trigger log error: %{public}s', [(error as Error).message]);
      return {
        code: 500,
        msg: (error as Error).message
      };
    }
  }
}
