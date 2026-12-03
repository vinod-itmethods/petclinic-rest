package org.springframework.samples.petclinic.rest.controller;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.MediaType;
import org.springframework.security.test.context.support.WithMockUser;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.context.WebApplicationContext;
import tools.jackson.databind.ObjectMapper;

import java.util.HashMap;
import java.util.Map;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@Transactional
@WithMockUser(roles = {"OWNER_ADMIN", "VET_ADMIN"})
class BlankFieldValidationTests {

    @Autowired
    private WebApplicationContext context;

    private MockMvc mockMvc;

    @BeforeEach
    void setup() {
        mockMvc = MockMvcBuilders.webAppContextSetup(context).build();
    }

    @ParameterizedTest
    @ValueSource(strings = {"firstName", "lastName", "address", "city", "telephone"})
    void shouldRejectBlankOwnerFieldOnCreateAndUpdate(String field) throws Exception {
        Map<String, String> owner = new HashMap<>(Map.of(
            "firstName", "George", "lastName", "Franklin", "address", "110 W. Liberty St.",
            "city", "Madison", "telephone", "6085551023"));
        owner.put(field, "   ");
        String body = new ObjectMapper().writeValueAsString(owner);

        mockMvc.perform(post("/api/owners").contentType(MediaType.APPLICATION_JSON).content(body))
            .andExpect(status().isBadRequest());
        mockMvc.perform(put("/api/owners/1").contentType(MediaType.APPLICATION_JSON).content(body))
            .andExpect(status().isBadRequest());
    }

    @ParameterizedTest
    @ValueSource(strings = {"   ", "\t\n"})
    void shouldRejectBlankPetTypeNameOnCreateAndUpdate(String name) throws Exception {
        String body = new ObjectMapper().writeValueAsString(Map.of("name", name));

        mockMvc.perform(post("/api/pettypes").contentType(MediaType.APPLICATION_JSON).content(body))
            .andExpect(status().isBadRequest())
            .andExpect(jsonPath("$.title").value("MethodArgumentNotValidException"))
            .andExpect(jsonPath("$.schemaValidationErrors[0].field").value("name"));
        String updateBody = new ObjectMapper().writeValueAsString(Map.of("id", 1, "name", name));
        mockMvc.perform(put("/api/pettypes/1").contentType(MediaType.APPLICATION_JSON).content(updateBody))
            .andExpect(status().isBadRequest())
            .andExpect(jsonPath("$.title").value("MethodArgumentNotValidException"))
            .andExpect(jsonPath("$.schemaValidationErrors[0].field").value("name"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"   ", "\t\n"})
    void shouldRejectBlankVisitDescriptionOnCreateAndUpdate(String description) throws Exception {
        String body = new ObjectMapper().writeValueAsString(Map.of(
            "date", "2020-01-01", "description", description, "petId", 1));

        mockMvc.perform(post("/api/visits").contentType(MediaType.APPLICATION_JSON).content(body))
            .andExpect(status().isBadRequest())
            .andExpect(jsonPath("$.title").value("ConstraintViolationException"));
        mockMvc.perform(put("/api/visits/1").contentType(MediaType.APPLICATION_JSON).content(body))
            .andExpect(status().isBadRequest())
            .andExpect(jsonPath("$.title").value("ConstraintViolationException"));
    }
}
