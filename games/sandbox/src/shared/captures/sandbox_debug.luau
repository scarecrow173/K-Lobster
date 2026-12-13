--!strict

return {
	sceneId = "sandbox_debug",
	mode = "debug",
	duration = 3,
	prerollSeconds = 0.2,
	postrollSeconds = 0.2,
	cameraSpline = {
		{
			time = 0,
			position = { 7, 5, 7 },
			lookAt = { 0, 4, 0 },
		},
		{
			time = 1.5,
			position = { 0, 4.5, 10 },
			lookAt = { 0, 4, 0 },
		},
		{
			time = 3,
			position = { -7, 5, 7 },
			lookAt = { 0, 4, 0 },
		},
	},
}
